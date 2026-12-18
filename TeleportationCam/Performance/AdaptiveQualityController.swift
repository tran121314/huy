import Foundation
import Vision

public struct AdaptiveProcessingPlan: Equatable, Sendable {
    public let inferenceWidth: Int
    public let segmentationEvery: Int
    public let particleScale: Double
    public let visionQuality: VNGeneratePersonSegmentationRequest.QualityLevel

    public init(
        inferenceWidth: Int,
        segmentationEvery: Int,
        particleScale: Double,
        visionQuality: VNGeneratePersonSegmentationRequest.QualityLevel
    ) {
        self.inferenceWidth = inferenceWidth
        self.segmentationEvery = segmentationEvery
        self.particleScale = particleScale
        self.visionQuality = visionQuality
    }
}

/// Scales inference resolution, segmentation cadence, and particle render load under thermal
/// or memory pressure without ever compromising PrivacyLock or CompleteHide guarantees.
public struct AdaptiveQualityController: Sendable {
    public init() {}

    public func computePlan(
        userQuality: ProcessingQuality,
        adaptiveEnabled: Bool,
        thermalState: ProcessInfo.ThermalState,
        memoryPressure: Bool
    ) -> AdaptiveProcessingPlan {
        let baseEvery = userQuality.rawValue
        let baseWidth: Int
        let baseVisionQuality: VNGeneratePersonSegmentationRequest.QualityLevel
        switch userQuality {
        case .smooth:
            baseWidth = 640
            baseVisionQuality = .balanced
        case .balanced:
            baseWidth = 480
            baseVisionQuality = .balanced
        case .powerSaver:
            baseWidth = 384
            baseVisionQuality = .fast
        }

        guard adaptiveEnabled else {
            return AdaptiveProcessingPlan(
                inferenceWidth: baseWidth,
                segmentationEvery: baseEvery,
                particleScale: 1.0,
                visionQuality: baseVisionQuality
            )
        }

        if memoryPressure || thermalState == .critical {
            return AdaptiveProcessingPlan(
                inferenceWidth: 320,
                segmentationEvery: 3,
                particleScale: 0.25,
                visionQuality: .fast
            )
        }

        switch thermalState {
        case .serious:
            return AdaptiveProcessingPlan(
                inferenceWidth: min(baseWidth, 416),
                segmentationEvery: max(baseEvery, 2),
                particleScale: 0.5,
                visionQuality: .fast
            )
        case .fair:
            return AdaptiveProcessingPlan(
                inferenceWidth: min(baseWidth, 512),
                segmentationEvery: baseEvery,
                particleScale: 0.85,
                visionQuality: baseVisionQuality
            )
        case .nominal:
            return AdaptiveProcessingPlan(
                inferenceWidth: baseWidth,
                segmentationEvery: baseEvery,
                particleScale: 1.0,
                visionQuality: baseVisionQuality
            )
        @unknown default:
            return AdaptiveProcessingPlan(
                inferenceWidth: baseWidth,
                segmentationEvery: baseEvery,
                particleScale: 1.0,
                visionQuality: baseVisionQuality
            )
        }
    }
}