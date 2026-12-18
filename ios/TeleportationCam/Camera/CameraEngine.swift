import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import simd

/// Canonical video frame delivered by either AVFoundation or ARKit.
public struct CapturedCameraFrame: @unchecked Sendable {
    public let sequence: UInt64
    public let generation: UInt64
    public let timestamp: TimeInterval
    public let pixelBuffer: CVPixelBuffer
    public let canonicalCIImage: CIImage
    public let canonicalWidth: Int
    public let canonicalHeight: Int
    public let deviceID: String
    public let position: CameraPosition
    public let lensKind: CameraLensKind
    public let zoomFactor: Double
    public let orientation: CanonicalOrientation
    public let isMirrored: Bool
    public let intrinsics: CameraIntrinsicsMatrix?
}

/// Thread-safe single-slot latest frame buffer (never queues stale frames).
public final class LatestFrameSlot<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?
    private var droppedCount: Int = 0

    public init() {}

    public func store(_ newValue: T) {
        lock.lock()
        if value != nil {
            droppedCount += 1
        }
        value = newValue
        lock.unlock()
    }

    public func take() -> T? {
        lock.lock()
        defer { lock.unlock() }
        let current = value
        value = nil
        return current
    }

    public func consumeDroppedCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let count = droppedCount
        droppedCount = 0
        return count
    }

    public func clear() {
        lock.lock()
        value = nil
        lock.unlock()
    }
}

/// Native AVFoundation capture engine replacing desktop `Camera` + `macos_camera.mm`.
/// Supports front/back switching, lens selection, zoom tracking, intrinsics extraction,
/// and orientation normalization into a single canonical coordinate system.
public final class CameraEngine: NSObject, @unchecked Sendable {
    public var onFrame: ((CapturedCameraFrame) -> Void)?
    public var onConfigurationChanged: ((CameraDeviceDescriptor, CanonicalOrientation, Double) -> Void)?
    public var onError: ((String) -> Void)?

    private let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let captureQueue = DispatchQueue(label: "com.teleportationcam.capture", qos: .userInteractive)
    private let sessionQueue = DispatchQueue(label: "com.teleportationcam.session", qos: .userInitiated)
    private let deviceManager = CameraDeviceManager()
    private let normalizer = OrientationNormalizer()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private let stateLock = NSLock()
    private var activeDevice: AVCaptureDevice?
    private var activeDescriptor: CameraDeviceDescriptor?
    private var targetOrientation: CanonicalOrientation = .portrait
    private var mirrorFront: Bool = true
    private var mirrorBack: Bool = false
    private var requestedZoom: Double = 1.0
    private var sequence: UInt64 = 0
    private var generation: UInt64 = 0
    private var isPausedForExternalSession: Bool = false

    public private(set) var isRunning: Bool = false

    public override init() {
        super.init()
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ]
        videoOutput.setSampleBufferDelegate(self, queue: captureQueue)
    }

    public func availableDevices() -> [CameraDeviceDescriptor] {
        deviceManager.discoverDevices()
    }

    public func updateOrientation(_ orientation: CanonicalOrientation) {
        stateLock.lock()
        targetOrientation = orientation
        let desc = activeDescriptor
        let zoom = requestedZoom
        stateLock.unlock()
        if let desc {
            onConfigurationChanged?(desc, orientation, zoom)
        }
    }

    public func updateMirror(front: Bool, back: Bool) {
        stateLock.lock()
        mirrorFront = front
        mirrorBack = back
        stateLock.unlock()
    }

    public func start(
        descriptor: CameraDeviceDescriptor? = nil,
        preferredPosition: CameraPosition = .front,
        targetFPS: Int = 30,
        orientation: CanonicalOrientation = .portrait
    ) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let devices = self.deviceManager.discoverDevices()
            let chosen = descriptor
                ?? devices.first(where: { $0.position == preferredPosition && $0.lensKind == .wide })
                ?? devices.first(where: { $0.position == preferredPosition })
                ?? devices.first
            guard let chosen, let avDevice = self.deviceManager.avCaptureDevice(for: chosen) else {
                self.onError?("Không tìm thấy camera khả dụng trên thiết bị.")
                return
            }
            self.configureAndStart(avDevice: avDevice, descriptor: chosen, targetFPS: targetFPS, orientation: orientation)
        }
    }

    public func switchCamera(to descriptor: CameraDeviceDescriptor, targetFPS: Int = 30) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard let avDevice = self.deviceManager.avCaptureDevice(for: descriptor) else {
                self.onError?("Không mở được camera đã chọn.")
                return
            }
            self.stateLock.lock()
            let orientation = self.targetOrientation
            self.requestedZoom = 1.0
            self.stateLock.unlock()
            self.configureAndStart(avDevice: avDevice, descriptor: descriptor, targetFPS: targetFPS, orientation: orientation)
        }
    }

    public func setZoomFactor(_ factor: Double) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            guard let device = self.activeDevice, let desc = self.activeDescriptor else {
                self.stateLock.unlock()
                return
            }
            let clamped = min(max(factor, desc.minZoomFactor), desc.maxZoomFactor)
            self.requestedZoom = clamped
            let orientation = self.targetOrientation
            self.stateLock.unlock()
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = CGFloat(clamped)
                device.unlockForConfiguration()
                self.onConfigurationChanged?(desc, orientation, clamped)
            } catch {
                self.onError?("Không chỉnh được mức zoom camera: \(error.localizedDescription)")
            }
        }
    }

    /// Releases hardware camera cleanly before ARKit ARSession takes ownership (and resumes afterward).
    public func suspendForARKit() {
        sessionQueue.sync {
            isPausedForExternalSession = true
            if session.isRunning {
                session.stopRunning()
            }
            isRunning = false
        }
    }

    public func resumeAfterARKit(targetFPS: Int = 30) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.isPausedForExternalSession = false
            self.stateLock.lock()
            let desc = self.activeDescriptor
            let orientation = self.targetOrientation
            self.stateLock.unlock()
            if let desc, let avDevice = self.deviceManager.avCaptureDevice(for: desc) {
                self.configureAndStart(avDevice: avDevice, descriptor: desc, targetFPS: targetFPS, orientation: orientation)
            }
        }
    }

    public func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.isRunning = false
        }
    }

    private func configureAndStart(
        avDevice: AVCaptureDevice,
        descriptor: CameraDeviceDescriptor,
        targetFPS: Int,
        orientation: CanonicalOrientation
    ) {
        session.beginConfiguration()
        for input in session.inputs {
            session.removeInput(input)
        }
        do {
            let input = try AVCaptureDeviceInput(device: avDevice)
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                onError?("Không thể gắn đầu vào camera.")
                return
            }
            session.addInput(input)
            if session.canSetSessionPreset(.hd1280x720) {
                session.sessionPreset = .hd1280x720
            }
            if !session.outputs.contains(videoOutput), session.canAddOutput(videoOutput) {
                session.addOutput(videoOutput)
            }
            if let connection = videoOutput.connection(with: .video), connection.isCameraIntrinsicMatrixDeliverySupported {
                connection.isCameraIntrinsicMatrixDeliveryEnabled = true
            }
            session.commitConfiguration()

            try avDevice.lockForConfiguration()
            let desiredFPS = Double(min(max(targetFPS, 15), 60))
            let supported = avDevice.activeFormat.videoSupportedFrameRateRanges.contains {
                desiredFPS >= $0.minFrameRate && desiredFPS <= $0.maxFrameRate
            }
            if supported {
                avDevice.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(desiredFPS))
                avDevice.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: CMTimeScale(desiredFPS))
            }
            avDevice.videoZoomFactor = CGFloat(min(max(requestedZoom, descriptor.minZoomFactor), descriptor.maxZoomFactor))
            avDevice.unlockForConfiguration()

            stateLock.lock()
            activeDevice = avDevice
            activeDescriptor = descriptor
            targetOrientation = orientation
            generation += 1
            stateLock.unlock()

            if !isPausedForExternalSession && !session.isRunning {
                session.startRunning()
            }
            isRunning = session.isRunning
            onConfigurationChanged?(descriptor, orientation, requestedZoom)
        } catch {
            session.commitConfiguration()
            onError?("Lỗi cấu hình AVFoundation: \(error.localizedDescription)")
        }
    }
}

extension CameraEngine: AVCaptureVideoDataOutputSampleBufferDelegate {
    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        stateLock.lock()
        guard let desc = activeDescriptor else {
            stateLock.unlock()
            return
        }
        let orientation = targetOrientation
        let mirrored = desc.position == .front ? mirrorFront : mirrorBack
        let zoom = requestedZoom
        let gen = generation
        sequence &+= 1
        let seq = sequence
        stateLock.unlock()

        let rawWidth = CVPixelBufferGetWidth(pixelBuffer)
        let rawHeight = CVPixelBufferGetHeight(pixelBuffer)
        let rawCI = CIImage(cvPixelBuffer: pixelBuffer)
        let canonicalCI = normalizer.normalizeCIImage(
            rawCI,
            target: orientation,
            position: desc.position,
            mirrored: mirrored
        )
        let canonicalSize = normalizer.canonicalSize(rawWidth: rawWidth, rawHeight: rawHeight, target: orientation)
        let intrinsics = extractIntrinsics(from: sampleBuffer, width: Int(canonicalSize.width), height: Int(canonicalSize.height))
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let timestamp = pts.isValid ? CMTimeGetSeconds(pts) : ProcessInfo.processInfo.systemUptime

        // Render canonical BGRA buffer when needed for CPU/Vision/PixelBuffer uniformity
        var canonicalBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        CVPixelBufferCreate(
            kCFAllocatorDefault,
            Int(canonicalSize.width),
            Int(canonicalSize.height),
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &canonicalBuffer
        )
        let outputBuffer = canonicalBuffer ?? pixelBuffer
        if let canonicalBuffer {
            ciContext.render(canonicalCI, to: canonicalBuffer, bounds: CGRect(origin: .zero, size: canonicalSize), colorSpace: CGColorSpaceCreateDeviceRGB())
        }

        let frame = CapturedCameraFrame(
            sequence: seq,
            generation: gen,
            timestamp: timestamp,
            pixelBuffer: outputBuffer,
            canonicalCIImage: canonicalCI,
            canonicalWidth: Int(canonicalSize.width),
            canonicalHeight: Int(canonicalSize.height),
            deviceID: desc.id,
            position: desc.position,
            lensKind: desc.lensKind,
            zoomFactor: zoom,
            orientation: orientation,
            isMirrored: mirrored,
            intrinsics: intrinsics
        )
        onFrame?(frame)
    }

    private func extractIntrinsics(from sampleBuffer: CMSampleBuffer, width: Int, height: Int) -> CameraIntrinsicsMatrix? {
        guard let data = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix, attachmentModeOut: nil) as? Data,
              data.count == MemoryLayout<matrix_float3x3>.size else {
            return nil
        }
        let matrix = data.withUnsafeBytes { $0.load(as: matrix_float3x3.self) }
        return CameraIntrinsicsMatrix(matrix: matrix, referenceWidth: width, referenceHeight: height)
    }
}
