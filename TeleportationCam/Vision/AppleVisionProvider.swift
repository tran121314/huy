import CoreImage
import CoreVideo
import Foundation
import Vision
import simd

/// Offline native Vision provider mapping Apple Vision hand pose (21 joints) & face landmarks
/// into the canonical MediaPipe-compatible coordinate space, plus optional MediaPipeTasksVision adapter.
public protocol HandAndFaceTracker: Sendable {
    func process(
        pixelBuffer: CVPixelBuffer,
        width: Int,
        height: Int,
        timestampMs: Int,
        sensitivity: Double
    ) -> GestureObservation
}

public final class AppleVisionTracker: HandAndFaceTracker, @unchecked Sendable {
    private let normalizer = OrientationNormalizer()
    private let handRequest: VNDetectHumanHandPoseRequest
    private let faceRequest: VNDetectFaceLandmarksRequest

    public init() {
        let hand = VNDetectHumanHandPoseRequest()
        hand.maximumHandCount = 2
        self.handRequest = hand
        self.faceRequest = VNDetectFaceLandmarksRequest()
    }

    public func process(
        pixelBuffer: CVPixelBuffer,
        width: Int,
        height: Int,
        timestampMs: Int,
        sensitivity: Double
    ) -> GestureObservation {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([handRequest, faceRequest])
        } catch {
            return GestureObservation(score: nil, reason: "Lỗi phân tích Vision: \(error.localizedDescription)")
        }

        let hands = extractHands(from: handRequest.results ?? [])
        let forehead = extractForehead(from: faceRequest.results?.first, width: width, height: height, sensitivity: sensitivity)
        return GestureGeometry.evaluate(
            hands: hands,
            faceLandmarks: nil,
            explicitForehead: forehead,
            width: width,
            height: height,
            sensitivity: sensitivity
        )
    }

    /// Maps Apple Vision's 21 hand joints to MediaPipe indices 0...20 in canonical top-left [0,1] coords.
    private func extractHands(from observations: [VNHumanHandPoseObservation]) -> [[SIMD3<Float>]] {
        let jointOrder: [VNHumanHandPoseObservation.JointName] = [
            .wrist,
            .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
            .indexMCP, .indexPIP, .indexDIP, .indexTip,
            .middleMCP, .middlePIP, .middleDIP, .middleTip,
            .ringMCP, .ringPIP, .ringDIP, .ringTip,
            .littleMCP, .littlePIP, .littleDIP, .littleTip
        ]

        var result: [[SIMD3<Float>]] = []
        for obs in observations.prefix(2) {
            guard let recognized = try? obs.recognizedPoints(.all) else { continue }
            var points: [SIMD3<Float>] = []
            points.reserveCapacity(21)
            var valid = true
            for joint in jointOrder {
                guard let pt = recognized[joint], pt.confidence > 0.15 else {
                    valid = false
                    break
                }
                points.append(normalizer.visionPointToCanonicalTopLeft(pt.location))
            }
            if valid && points.count == 21 {
                result.append(points)
            }
        }
        return result
    }

    /// Derives dynamic rotated forehead region from Vision face contour, eyebrows, and median line.
    private func extractForehead(
        from observation: VNFaceObservation?,
        width: Int,
        height: Int,
        sensitivity: Double
    ) -> ForeheadRegion? {
        guard let face = observation, let landmarks = face.landmarks else { return nil }
        let box = face.boundingBox
        let w = Float(width)
        let h = Float(height)

        func toPixel(_ normalizedInBox: CGPoint) -> SIMD2<Float> {
            let x = Float(box.origin.x + normalizedInBox.x * box.size.width) * w
            let y = Float(1.0 - (box.origin.y + normalizedInBox.y * box.size.height)) * h
            return SIMD2<Float>(x, y)
        }

        let leftEyebrow = landmarks.leftEyebrow?.normalizedPoints ?? []
        let rightEyebrow = landmarks.rightEyebrow?.normalizedPoints ?? []
        let contour = landmarks.faceContour?.normalizedPoints ?? []
        let median = landmarks.medianLine?.normalizedPoints ?? []

        let chin: SIMD2<Float>
        let leftCheek: SIMD2<Float>
        let rightCheek: SIMD2<Float>
        if contour.count >= 9 {
            leftCheek = toPixel(contour.first!)
            rightCheek = toPixel(contour.last!)
            chin = toPixel(contour[contour.count / 2])
        } else {
            leftCheek = SIMD2<Float>(Float(box.minX) * w, Float(1.0 - box.midY) * h)
            rightCheek = SIMD2<Float>(Float(box.maxX) * w, Float(1.0 - box.midY) * h)
            chin = SIMD2<Float>(Float(box.midX) * w, Float(1.0 - box.minY) * h)
        }

        let browMid: SIMD2<Float>
        if !leftEyebrow.isEmpty && !rightEyebrow.isEmpty {
            let lPt = toPixel(leftEyebrow[leftEyebrow.count / 2])
            let rPt = toPixel(rightEyebrow[rightEyebrow.count / 2])
            browMid = (lPt + rPt) * 0.5
        } else if let topMedian = median.first {
            browMid = toPixel(topMedian)
        } else {
            browMid = SIMD2<Float>(Float(box.midX) * w, Float(1.0 - (box.minY + box.height * 0.72)) * h)
        }

        let topCenter: SIMD2<Float>
        if let topMedian = median.first {
            topCenter = toPixel(topMedian)
        } else {
            topCenter = SIMD2<Float>(Float(box.midX) * w, Float(1.0 - box.maxY) * h)
        }

        return GestureGeometry.foreheadFromVisionGeometry(
            topCenter: topCenter,
            chinCenter: chin,
            leftCheek: leftCheek,
            rightCheek: rightCheek,
            browMidpoint: browMid,
            sensitivity: Float(sensitivity)
        )
    }
}
