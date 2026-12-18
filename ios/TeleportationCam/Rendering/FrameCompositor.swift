import CoreVideo
import Foundation
import Metal
import simd

/// Compositor supporting both GPU Metal execution and deterministic CPU parity rendering
/// (for unit-testing exact pixel outputs on Simulator and pixel-contract tests).
/// Enforces Fail-Closed privacy: live pixels are never read in COMPLETE_HIDE HIDDEN or LOCKED states.
public final class FrameCompositor: @unchecked Sendable {
    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let pipelineState: MTLComputePipelineState?
    private var textureCache: CVMetalTextureCache?

    public var isMetalReady: Bool { pipelineState != nil }

    public init() {
        let dev = MTLCreateSystemDefaultDevice()
        self.device = dev
        self.commandQueue = dev?.makeCommandQueue()
        if let dev, let library = dev.makeDefaultLibrary(),
           let fn = library.makeFunction(name: "instantTransmissionComposite") {
            self.pipelineState = try? dev.makeComputePipelineState(function: fn)
        } else {
            self.pipelineState = nil
        }
        if let dev {
            CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &textureCache)
        }
    }

    public func composite(
        liveFrame: PixelFrame,
        backgroundFrame: PixelFrame?,
        maskCanonical: [Float]?,
        decision: PrivacyRenderDecision,
        params: EffectRenderParameters,
        effectEngine: InstantTransmissionEngine,
        completeHide: Bool,
        privacyLocked: Bool
    ) -> PixelFrame {
        let w = liveFrame.width
        let h = liveFrame.height

        switch decision {
        case .neutralPrivacyLockFrame:
            return PrivacyGuard.neutralLockFrame(width: w, height: h)

        case .confirmedBackground:
            if let bg = backgroundFrame, bg.width == w, bg.height == h {
                // Return an independent copy so downstream consumers never mutate stored background
                return PixelFrame(width: w, height: h, bgraData: bg.bgraData, timestamp: liveFrame.timestamp)
            }
            return PrivacyGuard.neutralLockFrame(width: w, height: h)

        case .passThroughLive:
            return PixelFrame(width: w, height: h, bgraData: liveFrame.bgraData, timestamp: liveFrame.timestamp)

        case .transitionEffect:
            guard let bg = backgroundFrame, bg.width == w, bg.height == h else {
                return privacyLocked
                    ? PrivacyGuard.neutralLockFrame(width: w, height: h)
                    : PixelFrame(width: w, height: h, bgraData: liveFrame.bgraData, timestamp: liveFrame.timestamp)
            }

            let safeMask: [Float]
            if let maskCanonical, maskCanonical.count == w * h {
                safeMask = maskCanonical.map { $0.isFinite ? min(max($0, 0), 1) : 0 }
            } else {
                safeMask = [Float](repeating: 0, count: w * h)
            }

            if params.phase == .hidden {
                if completeHide || params.useWholeFrameDissolve {
                    return PixelFrame(width: w, height: h, bgraData: bg.bgraData, timestamp: liveFrame.timestamp)
                }
                return replacePerson(live: liveFrame, background: bg, mask: safeMask)
            }

            return renderTransitionCPU(
                live: liveFrame,
                background: bg,
                mask: safeMask,
                params: params,
                particles: effectEngine.particles,
                completeHide: completeHide
            )
        }
    }

    /// Exact port of `replace_person`: `frame * (1 - alpha) + background * alpha`.
    public func replacePerson(live: PixelFrame, background: PixelFrame, mask: [Float]) -> PixelFrame {
        precondition(live.width == background.width && live.height == background.height)
        precondition(mask.count == live.width * live.height)
        var out = [UInt8](repeating: 255, count: live.bgraData.count)
        for i in 0..<mask.count {
            let a = min(max(mask[i].isFinite ? mask[i] : 0, 0), 1)
            let inv = 1.0 - a
            let p = i * 4
            out[p] = UInt8(min(max(Float(live.bgraData[p]) * inv + Float(background.bgraData[p]) * a, 0), 255))
            out[p + 1] = UInt8(min(max(Float(live.bgraData[p + 1]) * inv + Float(background.bgraData[p + 1]) * a, 0), 255))
            out[p + 2] = UInt8(min(max(Float(live.bgraData[p + 2]) * inv + Float(background.bgraData[p + 2]) * a, 0), 255))
        }
        return PixelFrame(width: live.width, height: live.height, bgraData: out, timestamp: live.timestamp)
    }

    private func renderTransitionCPU(
        live: PixelFrame,
        background: PixelFrame,
        mask: [Float],
        params: EffectRenderParameters,
        particles: [EffectParticleSeed],
        completeHide: Bool
    ) -> PixelFrame {
        let w = live.width
        let h = live.height
        let cleaned = (completeHide || params.useWholeFrameDissolve)
            ? background
            : replacePerson(live: live, background: background, mask: mask)

        var out = [UInt8](repeating: 255, count: w * h * 4)

        if params.phase == .appearing && (completeHide || params.useWholeFrameDissolve) {
            let vis = Float(params.visibility)
            let inv = 1.0 - vis
            for p in stride(from: 0, to: out.count, by: 4) {
                out[p] = UInt8(min(max(Float(background.bgraData[p]) * inv + Float(live.bgraData[p]) * vis, 0), 255))
                out[p + 1] = UInt8(min(max(Float(background.bgraData[p + 1]) * inv + Float(live.bgraData[p + 1]) * vis, 0), 255))
                out[p + 2] = UInt8(min(max(Float(background.bgraData[p + 2]) * inv + Float(live.bgraData[p + 2]) * vis, 0), 255))
            }
        } else {
            // Compute mask centroid for scaling/contraction
            var sumM: Double = 0, sumX: Double = 0, sumY: Double = 0
            for y in 0..<h {
                for x in 0..<w {
                    let m = Double(mask[y * w + x])
                    if m > 0.01 {
                        sumM += m
                        sumX += Double(x) * m
                        sumY += Double(y) * m
                    }
                }
            }
            let cx = sumM > 1.0 ? sumX / sumM : Double(w) * 0.5
            let cy = sumM > 1.0 ? sumY / sumM : Double(h) * 0.5
            let sx = max(0.05, params.scaleX)
            let sy = max(0.05, params.scaleY)
            let shiftX = Double(w) * params.shiftNormalizedX
            let tx = cx * (1.0 - sx) + shiftX
            let ty = cy * (1.0 - sy)
            let vis = Float(params.visibility)

            // Premultiplied foreground warp eliminates dark boundary fringes
            for y in 0..<h {
                let srcYf = (Double(y) - ty) / sy
                for x in 0..<w {
                    let srcXf = (Double(x) - tx) / sx
                    let dst = (y * w + x) * 4

                    var fgB: Float = 0, fgG: Float = 0, fgR: Float = 0, fgM: Float = 0
                    if srcXf >= 0 && srcXf < Double(w - 1) && srcYf >= 0 && srcYf < Double(h - 1) {
                        let x0 = Int(srcXf), y0 = Int(srcYf)
                        let wx = Float(srcXf - Double(x0)), wy = Float(srcYf - Double(y0))
                        let idx00 = y0 * w + x0
                        let idx10 = idx00 + 1
                        let idx01 = idx00 + w
                        let idx11 = idx01 + 1

                        let m00 = mask[idx00], m10 = mask[idx10], m01 = mask[idx01], m11 = mask[idx11]
                        let w00 = (1 - wx) * (1 - wy)
                        let w10 = wx * (1 - wy)
                        let w01 = (1 - wx) * wy
                        let w11 = wx * wy
                        fgM = m00 * w00 + m10 * w10 + m01 * w01 + m11 * w11

                        fgB = Float(live.bgraData[idx00 * 4]) * m00 * w00 + Float(live.bgraData[idx10 * 4]) * m10 * w10 +
                              Float(live.bgraData[idx01 * 4]) * m01 * w01 + Float(live.bgraData[idx11 * 4]) * m11 * w11
                        fgG = Float(live.bgraData[idx00 * 4 + 1]) * m00 * w00 + Float(live.bgraData[idx10 * 4 + 1]) * m10 * w10 +
                              Float(live.bgraData[idx01 * 4 + 1]) * m01 * w01 + Float(live.bgraData[idx11 * 4 + 1]) * m11 * w11
                        fgR = Float(live.bgraData[idx00 * 4 + 2]) * m00 * w00 + Float(live.bgraData[idx10 * 4 + 2]) * m10 * w10 +
                              Float(live.bgraData[idx01 * 4 + 2]) * m01 * w01 + Float(live.bgraData[idx11 * 4 + 2]) * m11 * w11
                    }

                    let alpha = fgM * vis
                    let inv = 1.0 - alpha
                    out[dst] = UInt8(min(max(Float(cleaned.bgraData[dst]) * inv + fgB * vis, 0), 255))
                    out[dst + 1] = UInt8(min(max(Float(cleaned.bgraData[dst + 1]) * inv + fgG * vis, 0), 255))
                    out[dst + 2] = UInt8(min(max(Float(cleaned.bgraData[dst + 2]) * inv + fgR * vis, 0), 255))
                }
            }
        }

        if params.glowStrength > 0 && params.envelope > 0.001 {
            applyGlowAndParticles(
                to: &out,
                width: w,
                height: h,
                mask: mask,
                params: params,
                particles: particles
            )
        }
        return PixelFrame(width: w, height: h, bgraData: out, timestamp: live.timestamp)
    }

    private func applyGlowAndParticles(
        to out: inout [UInt8],
        width w: Int,
        height h: Int,
        mask: [Float],
        params: EffectRenderParameters,
        particles: [EffectParticleSeed]
    ) {
        var sumM: Double = 0, sumX: Double = 0, sumY: Double = 0
        for y in 0..<h {
            for x in 0..<w {
                let m = Double(mask[y * w + x])
                if m > 0.01 {
                    sumM += m; sumX += Double(x) * m; sumY += Double(y) * m
                }
            }
        }
        let cx = sumM > 1 ? sumX / sumM : Double(w) * 0.5
        let cy = sumM > 1 ? sumY / sumM : Double(h) * 0.5
        let glowMul = Float(params.envelope * params.glowStrength)

        // Add edge aura + radial flash
        for y in 0..<h {
            let dyNorm = (Double(y) - cy) / max(Double(h) * 0.5, 1.0)
            for x in 0..<w {
                let dxNorm = (Double(x) - cx) / max(Double(w) * 0.25, 1.0)
                let radial = Float(exp(-(dxNorm * dxNorm + dyNorm * dyNorm) * 2.0)) * Float(params.flash) * 0.75

                let xl = max(0, x - 2), xr = min(w - 1, x + 2)
                let yt = max(0, y - 2), yb = min(h - 1, y + 2)
                let mMax = max(max(mask[y * w + xl], mask[y * w + xr]), max(mask[yt * w + x], mask[yb * w + x]))
                let mMin = min(min(mask[y * w + xl], mask[y * w + xr]), min(mask[yt * w + x], mask[yb * w + x]))
                let edge = min(max((mMax - mMin) * 2.0, 0), 1)

                let addB = (edge * 240.0 + radial * 180.0) * glowMul
                let addG = (edge * 190.0 + radial * 210.0) * glowMul
                let addR = (edge * 100.0 + radial * 255.0) * glowMul

                let dst = (y * w + x) * 4
                out[dst] = UInt8(min(255, Int(Float(out[dst]) + addB)))
                out[dst + 1] = UInt8(min(255, Int(Float(out[dst + 1]) + addG)))
                out[dst + 2] = UInt8(min(255, Int(Float(out[dst + 2]) + addR)))
            }
        }

        // Radial speed trails + particles
        let count = params.phase == .appearing ? 18 : particles.count
        let pMul = Float(params.particleIntensity * params.envelope * max(0.2, params.glowStrength))
        guard pMul > 0.01 else { return }

        for seed in particles.prefix(count) {
            let theta = seed.angleFraction * 2.0 * .pi
            let radius = (0.05 + seed.distance * 0.35 + params.progress * 0.28) * Double(h)
            let px = Int(cx + cos(theta) * radius)
            let py = Int(cy + sin(theta) * radius)
            let trail = max(2, Int((0.02 + seed.trailLength * 0.13) * Double(w) * params.envelope))
            let dotR = 1 + Int(seed.sizeOffset * 2.0)

            // Trail line
            for step in 0...trail {
                let tx = params.phase == .appearing ? px : (px - step)
                let ty = params.phase == .appearing ? (py - step / 2) : py
                guard tx >= 0, tx < w, ty >= 0, ty < h else { continue }
                let idx = (ty * w + tx) * 4
                out[idx] = UInt8(min(255, Int(Float(out[idx]) + 180 * pMul)))
                out[idx + 1] = UInt8(min(255, Int(Float(out[idx + 1]) + 155 * pMul)))
                out[idx + 2] = UInt8(min(255, Int(Float(out[idx + 2]) + 80 * pMul)))
            }
            // Particle core dot
            for dy in -dotR...dotR {
                for dx in -dotR...dotR where dx * dx + dy * dy <= dotR * dotR {
                    let tx = px + dx, ty = py + dy
                    guard tx >= 0, tx < w, ty >= 0, ty < h else { continue }
                    let idx = (ty * w + tx) * 4
                    out[idx] = UInt8(min(255, Int(Float(out[idx]) + 255 * pMul)))
                    out[idx + 1] = UInt8(min(255, Int(Float(out[idx + 1]) + 240 * pMul)))
                    out[idx + 2] = UInt8(min(255, Int(Float(out[idx + 2]) + 200 * pMul)))
                }
            }
        }
    }
}
