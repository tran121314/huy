import Combine
import CoreImage
import CoreVideo
import Foundation
import SwiftUI
import simd
#if os(iOS)
import UIKit
#endif

/// Coordinates asynchronous AVFoundation/ARKit intake, Vision inference, Background engines,
/// Effect state machine, Fail-Closed PrivacyGuard, Metal/CPU compositing, Audio, and MP4 export.
/// Guarantees zero heavy video/AI work executes on `@MainActor`.
public final class PipelineCoordinator: ObservableObject, @unchecked Sendable {
    // MARK: - Published UI Snapshot State
    @Published public internal(set) var isCameraRunning: Bool = false
    @Published public internal(set) var availableDevices: [CameraDeviceDescriptor] = []
    @Published public internal(set) var selectedDevice: CameraDeviceDescriptor?
    @Published public internal(set) var currentZoom: Double = 1.0
    @Published public internal(set) var currentOrientation: CanonicalOrientation = .portrait
    @Published public internal(set) var captureMode: BackgroundCaptureMode = .fixed
    @Published public internal(set) var backgroundHealth: BackgroundHealthState = .missing
    @Published public internal(set) var teleportState: TeleportState = .visible
    @Published public internal(set) var isPrivacyLocked: Bool = false
    @Published public internal(set) var gestureLabel: String = "Đang chờ camera"
    @Published public internal(set) var gestureProgress: Double = 0
    @Published public internal(set) var gestureScore: Double = 0
    @Published public internal(set) var metrics: PipelineMetrics = PipelineMetrics()
    @Published public internal(set) var statusBanner: String = "Sẵn sàng"
    @Published public internal(set) var warningBanner: String = ""
    @Published public internal(set) var isRecordingVideo: Bool = false
    @Published public internal(set) var exportedVideos: [ExportedVideoItem] = []

    @Published public internal(set) var previewImage: CGImage?
    @Published public internal(set) var confirmedBackgroundPreview: CGImage?
    @Published public internal(set) var confirmedMetadata: BackgroundMetadata?
    @Published public internal(set) var pendingCandidatePreview: CGImage?
    @Published public internal(set) var inPlacePreview: InPlaceRoomScanner.Preview?
    @Published public internal(set) var inPlacePreviewImage: CGImage?
    @Published public internal(set) var panoramaPreview: PanoramaBackgroundScanner.PanoramaPreview?
    @Published public internal(set) var panoramaPreviewImage: CGImage?
    @Published public internal(set) var dynamicProgress: DynamicRecordingProgress?
    @Published public internal(set) var spatialStats: SpatialMeshStats = SpatialMeshStats(anchorCount: 0, vertexCount: 0, faceCount: 0, keyframeCount: 0, estimatedMemoryMB: 0, usesLiDAR: false)
    @Published public internal(set) var spatialCapabilities: SpatialCapabilities = SpatialCapabilityChecker.current(for: .front)
    @Published public internal(set) var spatialTracking: SpatialTrackingQuality = .notAvailable
    @Published public internal(set) var hasRememberedForCurrentCamera: Bool = false

    // MARK: - Subsystems
    public let settings: AppSettings
    public let cameraEngine = CameraEngine()
    public let backgroundEngine = BackgroundEngine()
    public let gestureGate = GestureStateMachine()
    public let segmentationEngine = PersonSegmentationEngine()
    public let effectEngine = InstantTransmissionEngine()
    public let privacyGuard: PrivacyGuard
    public let compositor = FrameCompositor()
    public let soundEngine = SoundEffectEngine()
    public let repository = BackgroundRepository()
    public let videoExporter = VideoExportManager()
    public let performanceMonitor = PerformanceMonitor()
    public let adaptiveQuality = AdaptiveQualityController()

    let visionTracker: HandAndFaceTracker = VisionTrackerFactory.makeBestAvailableTracker()
    let latestFrameSlot = LatestFrameSlot<CapturedCameraFrame>()
    let visionQueue = DispatchQueue(label: "com.teleportationcam.vision", qos: .userInitiated)
    let stateLock = NSLock()
    let normalizer = OrientationNormalizer()

    var workerLoopActive = false
    var frameIndex: Int = 0
    var lastTimestampMs: Int = -1
    var isSwitchingCamera = false
    var activeSpatialTransform: simd_float4x4?
    var lastActiveGeneration: UInt64 = 0
    var latestSpatialDepth: (values: [Float], width: Int, height: Int)?

    public init(settings: AppSettings = AppSettings()) {
        self.settings = settings
        self.privacyGuard = PrivacyGuard(startHidden: settings.startHidden)
        self.isPrivacyLocked = settings.startHidden
        self.gestureGate.holdDuration = settings.holdDuration

        refreshDevices()
        refreshExports()
        bindCameraCallbacks()
        bindSpatialCallbacks()
        observeDeviceOrientation()
    }

    public func refreshDevices() {
        let devices = cameraEngine.availableDevices()
        let defaultDev = devices.first(where: { $0.position == settings.defaultCamera && $0.lensKind == .wide })
            ?? devices.first(where: { $0.position == settings.defaultCamera })
            ?? devices.first
        DispatchQueue.main.async {
            self.availableDevices = devices
            if self.selectedDevice == nil {
                self.selectedDevice = defaultDev
            }
            self.refreshRememberedStatus()
            if let pos = self.selectedDevice?.position {
                self.spatialCapabilities = self.backgroundEngine.spatialEngine.currentCapabilities(for: pos)
            }
        }
    }

    public func refreshExports() {
        let items = videoExporter.listExportedVideos()
        DispatchQueue.main.async {
            self.exportedVideos = items
        }
    }

    public func startCamera() {
        Task {
            let granted = await CameraDeviceManager().requestAccess()
            guard granted else {
                await MainActor.run {
                    self.warningBanner = "Vui lòng cấp quyền Camera trong Cài đặt iPhone."
                    self.statusBanner = "Không có quyền camera"
                }
                return
            }

            self.cameraEngine.updateMirror(front: self.settings.mirrorFront, back: self.settings.mirrorBack)
            self.gestureGate.holdDuration = self.settings.holdDuration
            if self.settings.startHidden {
                self.privacyGuard.lock()
                self.effectEngine.hide(backgroundReady: true)
            }
            self.backgroundEngine.movementDetector.startSensors()
            self.startWorkerLoop()
            self.cameraEngine.start(
                descriptor: self.selectedDevice,
                preferredPosition: self.settings.defaultCamera,
                targetFPS: 30,
                orientation: self.currentOrientation
            )
            await MainActor.run {
                self.isCameraRunning = true
                self.isPrivacyLocked = self.privacyGuard.isLocked
                self.statusBanner = "Đang khởi động camera…"
            }
        }
    }

    public func stopCamera() {
        workerLoopActive = false
        cameraEngine.stop()
        backgroundEngine.spatialEngine.stopSession()
        backgroundEngine.movementDetector.stopSensors()
        latestFrameSlot.clear()
        if isRecordingVideo {
            Task {
                _ = await self.videoExporter.stopRecording()
                self.refreshExports()
                await MainActor.run { self.isRecordingVideo = false }
            }
        }
        DispatchQueue.main.async {
            self.isCameraRunning = false
            self.statusBanner = "Camera đã tắt"
            self.previewImage = nil
        }
    }

    public func switchCameraPosition() {
        let currentPos = selectedDevice?.position ?? settings.defaultCamera
        let targetPos: CameraPosition = (currentPos == .front) ? .back : .front
        if let target = availableDevices.first(where: { $0.position == targetPos && $0.lensKind == .wide })
            ?? availableDevices.first(where: { $0.position == targetPos }) {
            selectCamera(target)
        }
    }

    public func selectCamera(_ descriptor: CameraDeviceDescriptor) {
        stateLock.lock()
        isSwitchingCamera = true
        stateLock.unlock()

        if descriptor.position == .front && captureMode == .spatial {
            captureMode = .fixed
            backgroundEngine.setMode(.fixed)
        }
        backgroundEngine.spatialEngine.stopSession()
        segmentationEngine.reset()
        gestureGate.requireRelease()

        DispatchQueue.main.async {
            self.selectedDevice = descriptor
            self.currentZoom = 1.0
            self.spatialCapabilities = self.backgroundEngine.spatialEngine.currentCapabilities(for: descriptor.position)
            self.refreshRememberedStatus()
            self.warningBanner = "Đã đổi sang \(descriptor.position.displayName) (\(descriptor.lensKind.displayName)) — cần đồng bộ nền mới."
        }
        if isCameraRunning {
            cameraEngine.switchCamera(to: descriptor)
        }
    }

    public func setZoom(_ factor: Double) {
        currentZoom = factor
        cameraEngine.setZoomFactor(factor)
    }

    public func updateOrientation(_ orientation: CanonicalOrientation) {
        guard currentOrientation != orientation else { return }
        currentOrientation = orientation
        cameraEngine.updateOrientation(orientation)
        refreshRememberedStatus()
    }

    public func setCaptureMode(_ mode: BackgroundCaptureMode) {
        if mode == .spatial && (selectedDevice?.position ?? .front) == .front {
            warningBanner = "Spatial 3D/2.5D chỉ hỗ trợ Camera sau."
            return
        }
        captureMode = mode
        backgroundEngine.setMode(mode)
    }

    public func togglePrivacyLock() {
        if privacyGuard.isLocked {
            unlockAndRestoreImmediate()
        } else {
            privacyGuard.lock()
            effectEngine.hide(backgroundReady: true)
            gestureGate.requireRelease()
            soundEngine.triggerHaptic(style: .medium)
            DispatchQueue.main.async {
                self.isPrivacyLocked = true
                self.teleportState = .hidden
                self.statusBanner = "Đã bật Khóa riêng tư (Fail-Closed)"
            }
        }
    }

    public func unlockAndRestoreImmediate() {
        privacyGuard.unlock()
        effectEngine.restore()
        gestureGate.requireRelease()
        soundEngine.triggerHaptic(style: .light)
        DispatchQueue.main.async {
            self.isPrivacyLocked = false
            self.teleportState = .visible
            self.statusBanner = "Đã hiện hình trực tiếp"
        }
    }

    public func triggerTeleport() {
        guard settings.enabled else {
            statusBanner = "Hãy bật dịch chuyển trong Cài đặt trước."
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let usable = backgroundEngine.activeHealth.isUsableForPrivacy && backgroundEngine.hasConfirmedBackgroundSource
        let returning = effectEngine.state == .hidden || privacyGuard.isLocked

        if privacyGuard.isLocked {
            guard usable else {
                statusBanner = "Chưa có nền hợp lệ để xuất hiện có hiệu ứng."
                return
            }
            privacyGuard.unlock()
            _ = effectEngine.hide(backgroundReady: true)
        }

        if effectEngine.trigger(now: now, backgroundReady: usable, quickExit: settings.quickDisappear) {
            gestureGate.requireRelease()
            if returning && settings.soundEnabled {
                soundEngine.playReturnCue(volume: settings.soundVolume, customPath: settings.customSoundPath, hapticsEnabled: settings.hapticFeedbackEnabled)
            } else if settings.hapticFeedbackEnabled {
                soundEngine.triggerHaptic(style: .light)
            }
        } else {
            statusBanner = "Hãy chụp hoặc xác nhận nền hợp lệ trước khi dịch chuyển."
        }
    }
}
