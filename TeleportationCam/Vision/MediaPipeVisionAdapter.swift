import CoreVideo
import Foundation
import simd

#if canImport(MediaPipeTasksVision)
import MediaPipeTasksVision
import UIKit

/// Optional MediaPipeTasksVision adapter used when SPM package `google-ai-edge/mediapipe`
/// and verified `.task` model bundles are linked into the Xcode project.
public final class MediaPipeVisionTracker: HandAndFaceTracker, @unchecked Sendable {
    private let handLandmarker: HandLandmarker
    private let faceLandmarker: FaceLandmarker

    public init(handModelPath: String, faceModelPath: String) throws {
        let handOpts = HandLandmarkerOptions()
        handOpts.baseOptions.modelAssetPath = handModelPath
        handOpts.runningMode = .video
        handOpts.numHands = 2
        handOpts.minHandDetectionConfidence = 0.55
        handOpts.minTrackingConfidence = 0.55
        self.handLandmarker = try HandLandmarker(options: handOpts)

        let faceOpts = FaceLandmarkerOptions()
        faceOpts.baseOptions.modelAssetPath = faceModelPath
        faceOpts.runningMode = .video
        faceOpts.numFaces = 1
        self.faceLandmarker = try FaceLandmarker(options: faceOpts)
    }

    public func process(
        pixelBuffer: CVPixelBuffer,
        width: Int,
        height: Int,
        timestampMs: Int,
        sensitivity: Double
    ) -> GestureObservation {
        guard let mpImage = try? MPImage(pixelBuffer: pixelBuffer) else {
            return GestureObservation(score: nil, reason: "Không chuyển đổi được frame cho MediaPipe")
        }
        let handResult = try? handLandmarker.detect(videoFrame: mpImage, timestampInMilliseconds: timestampMs)
        let faceResult = try? faceLandmarker.detect(videoFrame: mpImage, timestampInMilliseconds: timestampMs)

        let hands: [[SIMD3<Float>]] = (handResult?.landmarks ?? []).map { hand in
            hand.map { SIMD3<Float>($0.x, $0.y, $0.z) }
        }
        let face: [SIMD3<Float>]? = faceResult?.faceLandmarks.first?.map {
            SIMD3<Float>($0.x, $0.y, $0.z)
        }

        return GestureGeometry.evaluate(
            hands: hands,
            faceLandmarks: face,
            explicitForehead: nil,
            width: width,
            height: height,
            sensitivity: sensitivity
        )
    }
}
#endif

/// Factory selecting MediaPipeTasksVision when bundled & linked, otherwise falling back seamlessly
/// to Apple's offline Vision framework so the app works 100% out-of-the-box without network downloads.
public enum VisionTrackerFactory {
    public static func makeBestAvailableTracker() -> HandAndFaceTracker {
        #if canImport(MediaPipeTasksVision)
        if let handPath = Bundle.main.path(forResource: "hand_landmarker", ofType: "task"),
           let facePath = Bundle.main.path(forResource: "face_landmarker", ofType: "task"),
           let tracker = try? MediaPipeVisionTracker(handModelPath: handPath, faceModelPath: facePath) {
            return tracker
        }
        #endif
        return AppleVisionTracker()
    }
}
