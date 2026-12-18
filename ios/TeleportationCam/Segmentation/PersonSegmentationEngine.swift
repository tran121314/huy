import CoreVideo
import Foundation
import Vision

/// Port of `animecam/segmentation.py` `MaskSmoother`:
/// - Temporal adaptive smoothing (0.90 on fast motion > 0.25, 0.65 on steady pixels)
/// - Confidence ramp `clip((c - 0.15) / 0.65, 0, 1)`
/// - 3x3 boundary dilation for hair/shoulders/fingers
/// - 5x5 Gaussian smoothing (sigma 0.8) + bilinear resize to output dimensions
public final class MaskRefiner: @unchecked Sendable {
    private var previous: [Float]?
    private var previousWidth: Int = 0
    private var previousHeight: Int = 0
    private let lock = NSLock()

    public init() {}

    public func reset() {
        lock.lock()
        previous = nil
        previousWidth = 0
        previousHeight = 0
        lock.unlock()
    }

    public func apply(
        confidence: [Float],
        modelWidth: Int,
        modelHeight: Int,
        outputWidth: Int,
        outputHeight: Int
    ) -> [Float] {
        guard modelWidth > 0, modelHeight > 0, outputWidth > 0, outputHeight > 0,
              confidence.count == modelWidth * modelHeight else {
            return [Float](repeating: 0, count: max(1, outputWidth * outputHeight))
        }

        var smoothed = [Float](repeating: 0, count: confidence.count)
        for i in 0..<confidence.count {
            let v = confidence[i]
            smoothed[i] = v.isFinite ? min(max(v, 0), 1) : 0
        }

        lock.lock()
        if let prev = previous, previousWidth == modelWidth, previousHeight == modelHeight {
            for i in 0..<smoothed.count {
                let change = abs(smoothed[i] - prev[i])
                let weight: Float = change > 0.25 ? 0.90 : 0.65
                smoothed[i] = weight * smoothed[i] + (1.0 - weight) * prev[i]
            }
        }
        previous = smoothed
        previousWidth = modelWidth
        previousHeight = modelHeight
        lock.unlock()

        // Confidence threshold ramp
        var alpha = [Float](repeating: 0, count: smoothed.count)
        for i in 0..<smoothed.count {
            alpha[i] = min(max((smoothed[i] - 0.15) / 0.65, 0), 1)
        }

        // 3x3 dilation
        var dilated = [Float](repeating: 0, count: smoothed.count)
        for y in 0..<modelHeight {
            for x in 0..<modelWidth {
                var maxVal: Float = 0
                for dy in -1...1 {
                    let ny = y + dy
                    guard ny >= 0, ny < modelHeight else { continue }
                    for dx in -1...1 {
                        let nx = x + dx
                        if nx >= 0 && nx < modelWidth {
                            maxVal = max(maxVal, alpha[ny * modelWidth + nx])
                        }
                    }
                }
                dilated[y * modelWidth + x] = maxVal
            }
        }

        // Separable 5x5 Gaussian (sigma = 0.8)
        let kernel: [Float] = [0.02853, 0.23015, 0.48264, 0.23015, 0.02853]
        var horiz = [Float](repeating: 0, count: smoothed.count)
        for y in 0..<modelHeight {
            for x in 0..<modelWidth {
                var acc: Float = 0
                for k in -2...2 {
                    let sx = min(modelWidth - 1, max(0, x + k))
                    acc += dilated[y * modelWidth + sx] * kernel[k + 2]
                }
                horiz[y * modelWidth + x] = acc
            }
        }
        var blurred = [Float](repeating: 0, count: smoothed.count)
        for y in 0..<modelHeight {
            for x in 0..<modelWidth {
                var acc: Float = 0
                for k in -2...2 {
                    let sy = min(modelHeight - 1, max(0, y + k))
                    acc += horiz[sy * modelWidth + x] * kernel[k + 2]
                }
                blurred[y * modelWidth + x] = acc
            }
        }

        if modelWidth == outputWidth && modelHeight == outputHeight {
            return blurred
        }

        // Bilinear upscale to canonical output size
        var output = [Float](repeating: 0, count: outputWidth * outputHeight)
        let scaleX = Float(modelWidth - 1) / Float(max(1, outputWidth - 1))
        let scaleY = Float(modelHeight - 1) / Float(max(1, outputHeight - 1))
        for y in 0..<outputHeight {
            let fy = Float(y) * scaleY
            let y0 = Int(fy)
            let y1 = min(modelHeight - 1, y0 + 1)
            let wy = fy - Float(y0)
            for x in 0..<outputWidth {
                let fx = Float(x) * scaleX
                let x0 = Int(fx)
                let x1 = min(modelWidth - 1, x0 + 1)
                let wx = fx - Float(x0)

                let v00 = blurred[y0 * modelWidth + x0]
                let v10 = blurred[y0 * modelWidth + x1]
                let v01 = blurred[y1 * modelWidth + x0]
                let v11 = blurred[y1 * modelWidth + x1]
                let top = v00 * (1 - wx) + v10 * wx
                let bot = v01 * (1 - wx) + v11 * wx
                output[y * outputWidth + x] = top * (1 - wy) + bot * wy
            }
        }
        return output
    }
}

/// Real-time Person Segmentation Engine backed by Apple Vision `VNGeneratePersonSegmentationRequest`
/// with confidence validation, temporal smoothing, and fresh-mask tracking.
public final class PersonSegmentationEngine: @unchecked Sendable {
    public struct MaskResult: Sendable {
        public let mask: [Float]
        public let width: Int
        public let height: Int
        public let isFresh: Bool
        public let averageConfidence: Float
    }

    public let refiner = MaskRefiner()
    private let request = VNGeneratePersonSegmentationRequest()
    private var lastMask: MaskResult?
    private let lock = NSLock()

    public init(quality: VNGeneratePersonSegmentationRequest.QualityLevel = .balanced) {
        request.qualityLevel = quality
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
    }

    public func setQualityLevel(_ quality: VNGeneratePersonSegmentationRequest.QualityLevel) {
        lock.lock()
        request.qualityLevel = quality
        lock.unlock()
    }

    public func reset() {
        refiner.reset()
        lock.lock()
        lastMask = nil
        lock.unlock()
    }

    public func reusePreviousMaskIfValid(expectedWidth: Int, expectedHeight: Int) -> MaskResult? {
        lock.lock()
        defer { lock.unlock() }
        guard let prev = lastMask, prev.width == expectedWidth, prev.height == expectedHeight else {
            return nil
        }
        return MaskResult(mask: prev.mask, width: prev.width, height: prev.height, isFresh: false, averageConfidence: prev.averageConfidence)
    }

    public func process(pixelBuffer: CVPixelBuffer, outputWidth: Int, outputHeight: Int) -> MaskResult? {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let matteBuffer = request.results?.first?.pixelBuffer else {
            return nil
        }

        let mw = CVPixelBufferGetWidth(matteBuffer)
        let mh = CVPixelBufferGetHeight(matteBuffer)
        let strideBytes = CVPixelBufferGetBytesPerRow(matteBuffer)
        guard mw > 0, mh > 0, CVPixelBufferLockBaseAddress(matteBuffer, .readOnly) == kCVReturnSuccess else {
            return nil
        }
        defer { CVPixelBufferUnlockBaseAddress(matteBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(matteBuffer) else { return nil }

        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var raw = [Float](repeating: 0, count: mw * mh)
        var sum: Float = 0
        for y in 0..<mh {
            let row = ptr + y * strideBytes
            for x in 0..<mw {
                let v = Float(row[x]) / 255.0
                raw[y * mw + x] = v
                sum += v
            }
        }
        let refined = refiner.apply(confidence: raw, modelWidth: mw, modelHeight: mh, outputWidth: outputWidth, outputHeight: outputHeight)
        let result = MaskResult(
            mask: refined,
            width: outputWidth,
            height: outputHeight,
            isFresh: true,
            averageConfidence: sum / Float(max(1, raw.count))
        )
        lock.lock()
        lastMask = result
        lock.unlock()
        return result
    }
}
