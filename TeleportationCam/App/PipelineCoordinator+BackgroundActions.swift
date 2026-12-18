import CoreGraphics
import Foundation

extension PipelineCoordinator {
    public func startFixedBackgroundCapture() {
        guard isCameraRunning else { return }
        gestureGate.requireRelease()
        backgroundEngine.fixedCapturer.requestManualCapture(now: ProcessInfo.processInfo.systemUptime)
        statusBanner = "Rời khung hình — chuẩn bị chụp nền cố định"
    }

    public func armAutoCapture() {
        backgroundEngine.fixedCapturer.armAuto()
        statusBanner = "Đang chờ phòng trống ổn định 2 giây…"
    }

    public func confirmPendingBackground() {
        guard let candidate = backgroundEngine.fixedCapturer.confirmPendingCandidate() else { return }
        let sensor = backgroundEngine.movementDetector.currentSensorState()
        backgroundEngine.applyFixedBackground(
            image: candidate.image,
            metadata: candidate.metadata,
            attitude: sensor.quaternion,
            arTransform: activeSpatialTransform
        )
        updateConfirmedPreviewUI()
        statusBanner = "Đã áp dụng ảnh nền mới"
    }

    public func discardPendingBackground() {
        backgroundEngine.fixedCapturer.discardPendingCandidate()
        pendingCandidatePreview = nil
    }

    public func deleteActiveBackground() {
        backgroundEngine.deleteActiveBackground()
        confirmedBackgroundPreview = nil
        confirmedMetadata = nil
        pendingCandidatePreview = nil
        backgroundHealth = .missing
        statusBanner = "Đã xóa ảnh nền đang dùng"
    }

    public func startInPlaceScan() {
        guard isCameraRunning else { return }
        let size = normalizer.canonicalSize(rawWidth: 1280, rawHeight: 720, target: currentOrientation)
        backgroundEngine.inPlaceScanner = InPlaceRoomScanner(width: Int(size.width), height: Int(size.height))
        gestureGate.requireRelease()
        statusBanner = "Đang quét nền tại chỗ — nghiêng người sang hai bên"
    }

    public func rescanInPlaceRegion(_ normalizedBounds: CGRect) {
        backgroundEngine.inPlaceScanner?.rescan(normalizedBounds: normalizedBounds)
    }

    public func fillInPlaceGaps() {
        backgroundEngine.inPlaceScanner?.fillMissingGaps()
        if let preview = backgroundEngine.inPlaceScanner?.preview {
            inPlacePreview = preview
            inPlacePreviewImage = repository.makeCGImage(from: preview.previewImage)
        }
    }

    public func confirmInPlaceScan() {
        guard let scanner = backgroundEngine.inPlaceScanner,
              let result = scanner.finalizeResult(for: scanner.preview),
              let dev = selectedDevice else { return }
        let mirrored = dev.position == .front ? settings.mirrorFront : settings.mirrorBack
        let meta = BackgroundMetadata(
            cameraUniqueID: dev.id, cameraPosition: dev.position, lensKind: dev.lensKind,
            resolutionWidth: result.width, resolutionHeight: result.height,
            zoomFactor: currentZoom, orientation: currentOrientation, isMirrored: mirrored, mode: .inPlaceScan
        )
        let sensor = backgroundEngine.movementDetector.currentSensorState()
        backgroundEngine.applyFixedBackground(image: result, metadata: meta, attitude: sensor.quaternion)
        backgroundEngine.inPlaceScanner = nil
        inPlacePreview = nil
        inPlacePreviewImage = nil
        updateConfirmedPreviewUI()
        statusBanner = "Đã áp dụng nền quét tại chỗ"
    }

    public func startPanoramaScan() {
        guard isCameraRunning, let dev = selectedDevice else { return }
        let size = normalizer.canonicalSize(rawWidth: 1280, rawHeight: 720, target: currentOrientation)
        let mirrored = dev.position == .front ? settings.mirrorFront : settings.mirrorBack
        let meta = BackgroundMetadata(
            cameraUniqueID: dev.id, cameraPosition: dev.position, lensKind: dev.lensKind,
            resolutionWidth: Int(size.width), resolutionHeight: Int(size.height),
            zoomFactor: currentZoom, orientation: currentOrientation, isMirrored: mirrored, mode: .panorama
        )
        let scanner = PanoramaBackgroundScanner()
        let sensor = backgroundEngine.movementDetector.currentSensorState()
        scanner.beginScan(metadata: meta, initialAttitude: sensor.quaternion, initialTransform: activeSpatialTransform)
        backgroundEngine.panoramaScanner = scanner
        captureMode = .panorama
        statusBanner = "Quét toàn cảnh: xoay điện thoại chậm quanh một điểm"
    }

    public func confirmPanoramaScan() {
        guard let pano = backgroundEngine.panoramaScanner, pano.confirm(), let meta = pano.confirmedMetadata else { return }
        backgroundEngine.applyPanoramaBackground(metadata: meta)
        confirmedMetadata = meta
        backgroundHealth = .valid
        panoramaPreview = pano.preview
        panoramaPreviewImage = repository.makeCGImage(from: pano.preview.previewAtlas)
        statusBanner = "Đã xác nhận nền Panorama"
    }

    public func startSpatialScan() {
        guard let dev = selectedDevice, dev.position == .back else {
            warningBanner = "Spatial Scan chỉ hỗ trợ Camera sau."
            return
        }
        cameraEngine.suspendForARKit()
        captureMode = .spatial
        backgroundEngine.setMode(.spatial)
        let started = backgroundEngine.spatialEngine.startSession(orientation: currentOrientation)
        statusBanner = started
            ? "Spatial ARKit đang chạy (\(spatialCapabilities.reconstructionDescription))"
            : "Thiết bị không hỗ trợ ARKit World Tracking"
    }

    public func confirmSpatialScan() {
        guard let dev = selectedDevice else { return }
        let size = normalizer.canonicalSize(rawWidth: 1280, rawHeight: 720, target: currentOrientation)
        if let meta = backgroundEngine.spatialEngine.confirmScan(cameraUniqueID: dev.id, lens: dev.lensKind, zoom: currentZoom, resolution: size) {
            backgroundEngine.applySpatialBackground(metadata: meta)
            confirmedMetadata = meta
            backgroundHealth = .valid
            statusBanner = "Đã xác nhận Spatial Background"
        }
    }

    public func stopSpatialAndResumeStandardCamera() {
        backgroundEngine.spatialEngine.stopSession()
        cameraEngine.resumeAfterARKit()
    }

    public func startDynamicRecording() {
        guard isCameraRunning else { return }
        let size = normalizer.canonicalSize(rawWidth: 1280, rawHeight: 720, target: currentOrientation)
        privacyGuard.lock()
        effectEngine.hide(backgroundReady: true)
        backgroundEngine.dynamicRecorder = DynamicRoomRecorder(width: Int(size.width), height: Int(size.height))
        isPrivacyLocked = true
        statusBanner = "Đã khóa ẩn — đang chuẩn bị ghi nền động 5 giây"
    }

    public func confirmDynamicRecording() {
        guard let clip = backgroundEngine.dynamicRecorder?.progress.clip else { return }
        let sensor = backgroundEngine.movementDetector.currentSensorState()
        backgroundEngine.applyDynamicLoop(clip: clip, now: ProcessInfo.processInfo.systemUptime, attitude: sensor.quaternion)
        backgroundEngine.dynamicRecorder = nil
        dynamicProgress = nil
        updateConfirmedPreviewUI()
        statusBanner = "Đang dùng nền động 5 giây (khóa ẩn vẫn giữ)"
    }

    public func stopDynamicToStill() {
        backgroundEngine.stopDynamicLoopToStill()
        statusBanner = "Đã chuyển nền động sang nền tĩnh"
    }

    public func cancelActiveScan() {
        backgroundEngine.inPlaceScanner = nil
        backgroundEngine.panoramaScanner = nil
        backgroundEngine.dynamicRecorder = nil
        inPlacePreview = nil
        inPlacePreviewImage = nil
        panoramaPreview = nil
        panoramaPreviewImage = nil
        dynamicProgress = nil
    }

    public func rememberCurrentBackground() {
        guard let img = backgroundEngine.fixedCapturer.confirmedImage,
              let meta = backgroundEngine.activeMetadata else { return }
        do {
            try repository.saveRemembered(image: img, metadata: meta)
            refreshRememberedStatus()
            statusBanner = "Đã nhớ nền cho camera này"
        } catch {
            warningBanner = error.localizedDescription
        }
    }

    public func forgetRememberedBackground() {
        guard let dev = selectedDevice else { return }
        try? repository.forgetRemembered(cameraUniqueID: dev.id, position: dev.position, lens: dev.lensKind, orientation: currentOrientation)
        refreshRememberedStatus()
        statusBanner = "Đã xóa nền đã nhớ"
    }

    public func importBackgroundPNG(from url: URL) {
        guard let dev = selectedDevice else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = normalizer.canonicalSize(rawWidth: 1280, rawHeight: 720, target: currentOrientation)
            let frame = try repository.readPNG(from: url, expectedSize: size)
            let mirrored = dev.position == .front ? settings.mirrorFront : settings.mirrorBack
            let meta = BackgroundMetadata(
                cameraUniqueID: dev.id, cameraPosition: dev.position, lensKind: dev.lensKind,
                resolutionWidth: frame.width, resolutionHeight: frame.height,
                zoomFactor: currentZoom, orientation: currentOrientation, isMirrored: mirrored, mode: .fixed
            )
            let sensor = backgroundEngine.movementDetector.currentSensorState()
            backgroundEngine.applyFixedBackground(image: frame, metadata: meta, attitude: sensor.quaternion)
            updateConfirmedPreviewUI()
            statusBanner = "Đã nhập ảnh nền PNG"
        } catch {
            warningBanner = error.localizedDescription
        }
    }

    public func toggleVideoRecording() {
        if isRecordingVideo {
            Task {
                _ = await self.videoExporter.stopRecording()
                self.refreshExports()
                await MainActor.run {
                    self.isRecordingVideo = false
                    self.statusBanner = "Đã lưu video MP4 vào Thư viện xuất"
                }
            }
        } else {
            let size = normalizer.canonicalSize(rawWidth: 1280, rawHeight: 720, target: currentOrientation)
            do {
                try videoExporter.startRecording(width: Int(size.width), height: Int(size.height))
                isRecordingVideo = true
                statusBanner = "Đang quay video đầu ra…"
            } catch {
                warningBanner = error.localizedDescription
            }
        }
    }
}
