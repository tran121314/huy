import Foundation

/// Exact port of `animecam/lighting.py`:
/// Estimates one bounded global brightness offset [-18, +18] from 4x4 spatial tiles
/// using only safe unmasked pixels, requiring >= 7 tiles across >= 3 quadrants and 3 consecutive confirmations.
/// Never reads live pixels into output; adjusts only the saved background LUT.
public final class BackgroundLightingAdapter: @unchecked Sendable {
    public static let sampleWidth = 160
    public static let sampleHeight = 96
    public static let sampleInterval: TimeInterval = 0.20
    public static let maxOffset: Int = 18

    private var savedKey: UUID?
    private var referenceLuma: [Float]?
    private var renderedImage: PixelFrame?
    private var offsetValue: Double = 0
    private var lastSampleTime: TimeInterval?
    private var candidateOffset: Double?
    private var matchCount: Int = 0

    public var currentRoundedOffset: Int { Int(offsetValue.rounded()) }

    public init() {}

    public func reset() {
        savedKey = nil
        referenceLuma = nil
        renderedImage = nil
        offsetValue = 0
        pause()
    }

    public func pause() {
        lastSampleTime = nil
        candidateOffset = nil
        matchCount = 0
    }

    public func adjustedImage(for saved: PixelFrame?, metadataID: UUID?) -> PixelFrame? {
        guard let saved else { return nil }
        if metadataID != nil && metadataID == savedKey {
            return renderedImage ?? saved
        }
        return saved
    }

    public func adjustMotionFrame(_ frame: PixelFrame) -> PixelFrame {
        let offset = currentRoundedOffset
        guard offset != 0 else { return frame }
        var bytes = frame.bgraData
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = UInt8(min(max(Int(bytes[i]) + offset, 0), 255))
            bytes[i + 1] = UInt8(min(max(Int(bytes[i + 1]) + offset, 0), 255))
            bytes[i + 2] = UInt8(min(max(Int(bytes[i + 2]) + offset, 0), 255))
        }
        return PixelFrame(width: frame.width, height: frame.height, bgraData: bytes, timestamp: frame.timestamp)
    }

    public func update(saved: PixelFrame?, metadataID: UUID?, liveFrame: PixelFrame, maskCanonical: [Float], now: TimeInterval) {
        guard let saved, let metadataID else {
            reset()
            return
        }
        if savedKey != metadataID {
            reset()
            savedKey = metadataID
            renderedImage = saved
            referenceLuma = Self.downsampleLuma160x96(frame: saved)
        }

        if let last = lastSampleTime {
            let elapsed = now - last
            if elapsed < Self.sampleInterval { return }
            if elapsed > Self.sampleInterval * 3.0 { pause() }
        }
        lastSampleTime = now

        guard let refLuma = referenceLuma,
              let target = estimateOffset(reference: refLuma, frame: liveFrame, maskCanonical: maskCanonical) else {
            candidateOffset = nil
            matchCount = 0
            return
        }

        if let candidate = candidateOffset, abs(target - candidate) <= 2.0 {
            matchCount += 1
        } else {
            candidateOffset = target
            matchCount = 1
            return
        }
        guard matchCount >= 3 else { return }

        let previous = currentRoundedOffset
        let delta = target - offsetValue
        if abs(delta) < 0.6 {
            offsetValue += delta
        } else {
            offsetValue += max(-2.0, min(2.0, delta * 0.35))
        }
        let rounded = currentRoundedOffset
        if rounded != previous {
            if rounded == 0 {
                renderedImage = saved
            } else {
                var lutBytes = saved.bgraData
                for i in stride(from: 0, to: lutBytes.count, by: 4) {
                    lutBytes[i] = UInt8(min(max(Int(lutBytes[i]) + rounded, 0), 255))
                    lutBytes[i + 1] = UInt8(min(max(Int(lutBytes[i + 1]) + rounded, 0), 255))
                    lutBytes[i + 2] = UInt8(min(max(Int(lutBytes[i + 2]) + rounded, 0), 255))
                }
                renderedImage = PixelFrame(width: saved.width, height: saved.height, bgraData: lutBytes, timestamp: saved.timestamp)
            }
        }
    }

    private func estimateOffset(reference: [Float], frame: PixelFrame, maskCanonical: [Float]) -> Double? {
        guard maskCanonical.count == frame.width * frame.height else { return nil }
        for v in maskCanonical where !v.isFinite { return nil }

        let w = Self.sampleWidth
        let h = Self.sampleHeight
        let luma = Self.downsampleLuma160x96(frame: frame)

        // 9x9 safety dilation on mask > 0.08
        var safe = [Bool](repeating: true, count: w * h)
        for y in 0..<h {
            let sy = min(frame.height - 1, (y * frame.height) / h)
            for x in 0..<w {
                let sx = min(frame.width - 1, (x * frame.width) / w)
                if maskCanonical[sy * frame.width + sx] > 0.08 {
                    for dy in -4...4 {
                        let ny = y + dy
                        if ny < 0 || ny >= h { continue }
                        for dx in -4...4 {
                            let nx = x + dx
                            if nx >= 0 && nx < w {
                                safe[ny * w + nx] = false
                            }
                        }
                    }
                }
            }
        }

        for i in 0..<(w * h) where safe[i] {
            if !(reference[i] >= 12 && reference[i] <= 243 && luma[i] >= 6 && luma[i] <= 249) {
                safe[i] = false
            }
        }

        let tileW = w / 4
        let tileH = h / 4
        var tiles: [(offset: Double, quadrant: Int)] = []

        for ty in 0..<4 {
            for tx in 0..<4 {
                var samples: [Float] = []
                samples.reserveCapacity(tileW * tileH)
                for py in (ty * tileH)..<((ty + 1) * tileH) {
                    for px in (tx * tileW)..<((tx + 1) * tileW) {
                        let idx = py * w + px
                        if safe[idx] {
                            samples.append(luma[idx] - reference[idx])
                        }
                    }
                }
                guard Double(samples.count) >= Double(tileW * tileH) * 0.65 else { continue }
                samples.sort()
                let median = samples[samples.count / 2]
                let consistent = samples.filter { abs($0 - median) <= 5.0 }.count
                if Double(consistent) / Double(samples.count) >= 0.85 {
                    let quadrant = (ty / 2) * 2 + (tx / 2)
                    tiles.append((Double(median), quadrant))
                }
            }
        }

        guard tiles.count >= 7 else { return nil }
        let sortedOffsets = tiles.map { $0.offset }.sorted()
        let target = sortedOffsets[sortedOffsets.count / 2]
        guard abs(target) <= Double(Self.maxOffset) else { return nil }
        let matchingQuadrants = Set(tiles.filter { abs($0.offset - target) <= 3.0 }.map { $0.quadrant })
        let matchingCount = tiles.filter { abs($0.offset - target) <= 3.0 }.count
        guard Double(matchingCount) >= max(7.0, Double(tiles.count) * 0.8), matchingQuadrants.count >= 3 else {
            return nil
        }
        return target
    }

    private static func downsampleLuma160x96(frame: PixelFrame) -> [Float] {
        let w = sampleWidth, h = sampleHeight
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let sy = min(frame.height - 1, (y * frame.height) / h)
            for x in 0..<w {
                let sx = min(frame.width - 1, (x * frame.width) / w)
                let p = frame.pixel(x: sx, y: sy)
                out[y * w + x] = 0.114 * Float(p.b) + 0.587 * Float(p.g) + 0.299 * Float(p.r)
            }
        }
        return out
    }
}
