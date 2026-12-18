import Foundation
import simd

/// Unified Background Engine coordinating Fixed, In-Place Scan, Panorama, Spatial, and Dynamic Loop modes,
/// enforcing movement-based STALE invalidation and cross-camera metadata checks.
public final class BackgroundEngine: @unchecked Sendable {
    public let fixedCapturer = FixedBackgroundCapturer()
    public let lighting = BackgroundLightingAdapter()
    public let movementDetector = CameraMovementDetector()
    public let spatialEngine = SpatialBackgroundEngine()

    public private(set) var activeMode: BackgroundCaptureMode = .fixed
    public private(set) var activeHealth: BackgroundHealthState = .missing
    public private(set) var activeMetadata: BackgroundMetadata?
    public var inPlaceScanner: InPlaceRoomScanner?
    public var panoramaScanner: PanoramaBackgroundScanner?
    public var dynamicRecorder: DynamicRoomRecorder?
    public private(set) var dynamicPlayer: DynamicLoopPlayer?
    public private(set) var dynamicStartedAt: TimeInterval = 0

    private let normalizer = OrientationNormalizer()
    private var lastDynamicPoseAttitude: simd_quatd?

    public init() {}

    public func setMode(_ mode: BackgroundCaptureMode) {
        activeMode = mode
    }

    public func applyFixedBackground(
        image: PixelFrame,
        metadata: BackgroundMetadata,
        attitude: simd_quatd? = nil,
        arTransform: simd_float4x4? = nil
    ) {
        dynamicPlayer = nil
        fixedCapturer.applyConfirmed(image: image, metadata: metadata)
        activeMetadata = metadata
        activeMode = metadata.mode
        activeHealth = .valid
        lighting.reset()
        movementDetector.anchor(
            metadata: metadata,
            luma160x90: FixedBackgroundCapturer.downsampleLuma160x90(frame: image),
            attitudeQuaternion: attitude,
            arTransform: arTransform
        )
    }

    public func applyDynamicLoop(
        clip: DynamicRoomClip,
        now: TimeInterval,
        attitude: simd_quatd? = nil,
        arTransform: simd_float4x4? = nil
    ) {
        let player = DynamicLoopPlayer(clip: clip)
        guard let poster = player.render(elapsed: 0) else { return }
        dynamicPlayer = player
        dynamicStartedAt = now
        fixedCapturer.applyConfirmed(image: poster, metadata: clip.metadata, statusMessage: "Đang dùng nền động 5 giây")
        activeMetadata = clip.metadata
        activeMode = .dynamicLoop
        activeHealth = .valid
        lighting.reset()
        movementDetector.anchor(
            metadata: clip.metadata,
            luma160x90: FixedBackgroundCapturer.downsampleLuma160x90(frame: poster),
            attitudeQuaternion: attitude,
            arTransform: arTransform
        )
    }

    public func applyPanoramaBackground(metadata: BackgroundMetadata) {
        dynamicPlayer = nil
        activeMetadata = metadata
        activeMode = .panorama
        activeHealth = .valid
        lighting.reset()
    }

    public func applySpatialBackground(metadata: BackgroundMetadata) {
        dynamicPlayer = nil
        activeMetadata = metadata
        activeMode = .spatial
        activeHealth = .valid
        lighting.reset()
    }

    public var hasConfirmedBackgroundSource: Bool {
        guard let meta = activeMetadata else {
            return fixedCapturer.confirmedImage != nil
        }
        switch meta.mode {
        case .fixed, .inPlaceScan, .dynamicLoop:
            return fixedCapturer.confirmedImage != nil
        case .panorama:
            return panoramaScanner?.hasConfirmedTiles == true
        case .spatial:
            return spatialEngine.hasConfirmedScan
        }
    }

    public func stopDynamicLoopToStill() {
        guard let currentStill = fixedCapturer.confirmedImage, let meta = activeMetadata else { return }
        dynamicPlayer = nil
        let stillMeta = BackgroundMetadata(
            cameraUniqueID: meta.cameraUniqueID,
            cameraPosition: meta.cameraPosition,
            lensKind: meta.lensKind,
            resolutionWidth: meta.resolutionWidth,
            resolutionHeight: meta.resolutionHeight,
            zoomFactor: meta.zoomFactor,
            orientation: meta.orientation,
            isMirrored: meta.isMirrored,
            intrinsics: meta.intrinsics,
            mode: .fixed,
            hasLiDAR: meta.hasLiDAR
        )
        fixedCapturer.applyConfirmed(image: currentStill, metadata: stillMeta, statusMessage: "Đang dùng nền tĩnh")
        activeMetadata = stillMeta
        activeMode = .fixed
        activeHealth = .valid
    }

    public func deleteActiveBackground() {
        fixedCapturer.invalidate()
        panoramaScanner?.invalidate()
        spatialEngine.invalidate()
        dynamicPlayer = nil
        activeMetadata = nil
        activeHealth = .missing
        lighting.reset()
        movementDetector.reset()
    }

    /// Evaluates camera movement, hardware compatibility, and lighting drift for the current frame.
    /// Transitions background health to `.stale` or `.incompatible` immediately when view changes.
    public func evaluateLiveState(
        sample: MovementSample,
        frame: PixelFrame?,
        maskCanonical: [Float]?,
        now: TimeInterval,
        spatialTracking: SpatialTrackingQuality = .normal
    ) -> BackgroundHealthState {
        guard let meta = activeMetadata else {
            activeHealth = fixedCapturer.isPendingCapture
                ? .capturing(fixedCapturer.status)
                : .missing
            return activeHealth
        }

        // Cross-camera / cross-orientation check first
        if let frame {
            let compat = normalizer.checkCompatibility(
                metadata: meta,
                currentDeviceID: sample.deviceID,
                position: sample.position,
                lens: sample.lensKind,
                orientation: sample.orientation,
                resolution: CGSize(width: frame.width, height: frame.height),
                zoomFactor: sample.zoomFactor,
                isMirrored: meta.isMirrored // mirrored state validated via camera config
            )
            if case .failure(let reason) = compat {
                activeHealth = .incompatible(reason.message)
                return activeHealth
            }
        }

        // Mode-specific validity checks
        switch meta.mode {
        case .fixed, .inPlaceScan, .dynamicLoop:
            let moveStatus = movementDetector.evaluate(sample: sample)
            switch moveStatus {
            case .stale(let reason):
                activeHealth = .stale(reason)
                return activeHealth
            case .warning(let reason):
                activeHealth = .warning(reason)
                return activeHealth
            case .stable:
                break
            }
        case .panorama:
            if let q = sample.attitudeQuaternion, let pano = panoramaScanner {
                if pano.renderView(for: q) == nil {
                    activeHealth = .stale("Góc nhìn hiện tại nằm ngoài vùng Panorama đã quét.")
                    return activeHealth
                }
            }
        case .spatial:
            if let transform = sample.arTransform {
                let (_, confidence) = spatialEngine.renderBackground(forTransform: transform, trackingQuality: spatialTracking)
                if !confidence.isReliable {
                    activeHealth = .stale(confidence.reason)
                    return activeHealth
                }
            } else {
                activeHealth = .stale("Chưa có dữ liệu định vị 6DoF ARKit.")
                return activeHealth
            }
        }

        if let frame, let maskCanonical, let luma = Optional(FixedBackgroundCapturer.downsampleLuma160x90(frame: frame)),
           luma.count == 160 * 90 {
            // Downsample canonical mask to 160x90 for drift check
            var mask160 = [Float](repeating: 0, count: 160 * 90)
            for y in 0..<90 {
                let sy = min(frame.height - 1, (y * frame.height) / 90)
                for x in 0..<160 {
                    let sx = min(frame.width - 1, (x * frame.width) / 160)
                    mask160[y * 160 + x] = maskCanonical[sy * frame.width + sx]
                }
            }
            let driftWarning = fixedCapturer.checkDrift(frame: frame, mask160x90: mask160)
            if !driftWarning.isEmpty {
                activeHealth = .warning(driftWarning)
                return activeHealth
            }
        }

        if lighting.currentRoundedOffset != 0 {
            activeHealth = .lightingAdjusted(offset: lighting.currentRoundedOffset)
        } else {
            activeHealth = .valid
        }
        return activeHealth
    }

    /// Resolves the validated background frame for rendering, returning nil if STALE or missing.
    public func resolveRenderBackground(
        now: TimeInterval,
        attitude: simd_quatd? = nil,
        arTransform: simd_float4x4? = nil,
        spatialTracking: SpatialTrackingQuality = .notAvailable
    ) -> PixelFrame? {
        guard activeHealth.isUsableForPrivacy, let meta = activeMetadata else {
            return nil
        }
        switch meta.mode {
        case .fixed, .inPlaceScan:
            return lighting.adjustedImage(for: fixedCapturer.confirmedImage, metadataID: meta.id)
        case .dynamicLoop:
            if let player = dynamicPlayer, let frame = player.render(elapsed: now - dynamicStartedAt) {
                return lighting.adjustMotionFrame(frame)
            }
            return nil
        case .panorama:
            guard let q = attitude, let pano = panoramaScanner else { return nil }
            return pano.renderView(for: q)
        case .spatial:
            guard let transform = arTransform else { return nil }
            let (frame, confidence) = spatialEngine.renderBackground(forTransform: transform, trackingQuality: spatialTracking)
            return confidence.isReliable ? frame : nil
        }
    }
}
