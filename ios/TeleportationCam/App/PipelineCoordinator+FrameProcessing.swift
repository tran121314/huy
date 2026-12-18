import CoreVideo
import Foundation
import simd
#if os(iOS)
import UIKit
#endif

extension PipelineCoordinator {
    func bindCameraCallbacks() {
        cameraEngine.onFrame = { [weak self] frame in
            self?.latestFrameSlot.store(frame)
        }
        cameraEngine.onConfigurationChanged = { [weak self] _, _, _ in
            guard let self else { return }
            self.stateLock.lock()
            self.isSwitchingCamera = false
            self.stateLock.unlock()
        }
        cameraEngine.onError = { [weak self] msg in
            DispatchQueue.main.async { self?.warningBanner = msg }
        }
    }

    func observeDeviceOrientation() {
        #if os(iOS)
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let mapped: CanonicalOrientation?
            switch UIDevice.current.orientation {
            case .portrait: mapped = .portrait
            case .portraitUpsideDown: mapped = .portraitUpsideDown
            case .landscapeLeft: mapped = .landscapeRight
            case .landscapeRight: mapped = .landscapeLeft
            default: mapped = nil
            }
            if let mapped {
                self.updateOrientation(mapped)
            }
        }
        #endif
    }

    func bindSpatialCallbacks() {
        backgroundEngine.spatialEngine.onScanUpdated = { [weak self] stats, quality in
            DispatchQueue.main.async {
                self?.spatialStats = stats
                self?.spatialTracking = quality
            }
        }
        backgroundEngine.spatialEngine.onCapturedFrame = { [weak self] captured, transform, depthValues, dw, dh, quality in
            guard let self else { return }
            self.stateLock.lock()
            self.activeSpatialTransform = transform
            self.latestSpatialDepth = depthValues.map { ($0, dw, dh) }
            self.stateLock.unlock()
            DispatchQueue.main.async {
                self.spatialTracking = quality
            }
            self.latestFrameSlot.store(captured)
        }
    }

    func startWorkerLoop() {
        guard !workerLoopActive else { return }
        workerLoopActive = true
        visionQueue.async { [weak self] in
            while let self, self.workerLoopActive {
                guard let captured = self.latestFrameSlot.take() else {
                    Thread.sleep(forTimeInterval: 0.004)
                    continue
                }
                self.processFrame(captured)
            }
        }
    }

    private func processFrame(_ captured: CapturedCameraFrame) {
        let now = ProcessInfo.processInfo.systemUptime
        let plan = adaptiveQuality.computePlan(
            userQuality: settings.processingQuality,
            adaptiveEnabled: settings.adaptiveQualityEnabled,
            thermalState: performanceMonitor.currentThermalState,
            memoryPressure: performanceMonitor.hasRecentMemoryPressure(now: now)
        )
        segmentationEngine.setQualityLevel(plan.visionQuality)

        if captured.generation != lastActiveGeneration {
            lastActiveGeneration = captured.generation
            segmentationEngine.reset()
            gestureGate.requireRelease()
        }

        let liveFrame = pixelFrame(from: captured.pixelBuffer, width: captured.canonicalWidth, height: captured.canonicalHeight, timestamp: captured.timestamp)
        lastTimestampMs = max(lastTimestampMs + 1, Int(now * 1000.0))

        let aiStart = ProcessInfo.processInfo.systemUptime
        let observation: GestureObservation
        if effectEngine.state == .disappearing || effectEngine.state == .appearing || privacyGuard.isLocked {
            observation = GestureObservation(score: nil, reason: privacyGuard.isLocked ? "Đã khóa riêng tư" : "Đang chạy hiệu ứng")
        } else {
            observation = visionTracker.process(
                pixelBuffer: captured.pixelBuffer,
                width: captured.canonicalWidth,
                height: captured.canonicalHeight,
                timestampMs: lastTimestampMs,
                sensitivity: settings.gestureSensitivity
            )
        }

        let needsFreshMask = (frameIndex % plan.segmentationEvery == 0)
            || backgroundEngine.fixedCapturer.isPendingCapture
            || backgroundEngine.inPlaceScanner != nil
            || backgroundEngine.panoramaScanner != nil
            || backgroundEngine.dynamicRecorder != nil
            || (settings.autoBackground && backgroundEngine.fixedCapturer.autoArmed)

        let segResult: PersonSegmentationEngine.MaskResult? = needsFreshMask
            ? segmentationEngine.process(pixelBuffer: captured.pixelBuffer, outputWidth: liveFrame.width, outputHeight: liveFrame.height)
            : segmentationEngine.reusePreviousMaskIfValid(expectedWidth: liveFrame.width, expectedHeight: liveFrame.height)

        let inferenceMs = (ProcessInfo.processInfo.systemUptime - aiStart) * 1000.0
        let maskArray = segResult?.mask ?? [Float](repeating: 0, count: liveFrame.width * liveFrame.height)

        gestureGate.holdDuration = settings.holdDuration
        let gestureStatus = gestureGate.update(score: observation.score, now: now)
        let trackedPerson = observation.hasTrackedPerson

        let metadataForCapture = BackgroundMetadata(
            cameraUniqueID: captured.deviceID, cameraPosition: captured.position, lensKind: captured.lensKind,
            resolutionWidth: liveFrame.width, resolutionHeight: liveFrame.height,
            zoomFactor: captured.zoomFactor, orientation: captured.orientation,
            isMirrored: captured.isMirrored, intrinsics: captured.intrinsics,
            mode: captureMode, hasLiDAR: spatialCapabilities.supportsLiDARMesh
        )

        if let recorder = backgroundEngine.dynamicRecorder {
            recorder.update(frame: liveFrame, mask: maskArray, trackedPerson: trackedPerson, metadata: metadataForCapture, now: now)
        } else if let scanner = backgroundEngine.inPlaceScanner {
            scanner.update(frame: liveFrame, maskCanonical: maskArray, handLandmarks: observation.hands, faceLandmarks: observation.faceLandmarks, now: now)
        } else if let pano = backgroundEngine.panoramaScanner, pano.isActivelyScanning {
            let sensor = backgroundEngine.movementDetector.currentSensorState()
            if let q = sensor.quaternion {
                _ = pano.ingestFrame(liveFrame, mask: maskArray, trackedPerson: trackedPerson, attitude: q, arTransform: activeSpatialTransform)
            }
        } else if captureMode == .spatial, backgroundEngine.spatialEngine.isActivelyScanning,
                  let transform = activeSpatialTransform, let intrinsics = captured.intrinsics {
            stateLock.lock()
            let depth = latestSpatialDepth
            stateLock.unlock()
            let kf = SpatialKeyframe(
                id: UUID(),
                transform: transform,
                intrinsics: intrinsics,
                frame: liveFrame,
                depthMap: depth?.values,
                depthWidth: depth?.width ?? 0,
                depthHeight: depth?.height ?? 0,
                timestamp: captured.timestamp
            )
            _ = backgroundEngine.spatialEngine.ingestKeyframe(kf, mask: maskArray, trackedPerson: trackedPerson)
        } else if captureMode != .panorama && captureMode != .spatial {
            backgroundEngine.fixedCapturer.updateAuto(
                frame: liveFrame, mask: maskArray, now: now,
                trackedPerson: trackedPerson,
                enabled: settings.autoBackground && effectEngine.state == .visible,
                fresh: segResult?.isFresh ?? false
            )
            if let candidate = backgroundEngine.fixedCapturer.updateCapture(
                frame: liveFrame, mask: maskArray, now: now,
                trackedPerson: trackedPerson, metadata: metadataForCapture, requireUserConfirmation: true
            ) {
                let previewCG = repository.makeCGImage(from: candidate.image)
                DispatchQueue.main.async { self.pendingCandidatePreview = previewCG }
            }
        }

        let sensor = backgroundEngine.movementDetector.currentSensorState()
        let luma = FixedBackgroundCapturer.downsampleLuma160x90(frame: liveFrame)
        let safeMask160 = downsampleSafeMask160x90(mask: maskArray, width: liveFrame.width, height: liveFrame.height)
        let moveSample = MovementSample(
            attitudeQuaternion: sensor.quaternion, userAccelerationG: sensor.acceleration,
            arTransform: activeSpatialTransform, luma160x90: luma, safeMask160x90: safeMask160,
            deviceID: captured.deviceID, position: captured.position, lensKind: captured.lensKind,
            zoomFactor: captured.zoomFactor, orientation: captured.orientation
        )
        let health = backgroundEngine.evaluateLiveState(sample: moveSample, frame: liveFrame, maskCanonical: maskArray, now: now, spatialTracking: spatialTracking)

        if gestureStatus.triggered && !privacyGuard.isLocked && settings.enabled && !backgroundEngine.fixedCapturer.isPendingCapture {
            let usable = health.isUsableForPrivacy
            let returning = effectEngine.state == .hidden
            if effectEngine.trigger(now: now, backgroundReady: usable, quickExit: settings.quickDisappear) {
                if returning && settings.soundEnabled {
                    soundEngine.playReturnCue(volume: settings.soundVolume, customPath: settings.customSoundPath, hapticsEnabled: settings.hapticFeedbackEnabled)
                } else if settings.hapticFeedbackEnabled {
                    soundEngine.triggerHaptic(style: .light)
                }
            }
        }

        if !settings.adaptBackgroundLight || effectEngine.state == .visible {
            backgroundEngine.lighting.reset()
        } else if effectEngine.state == .hidden, segResult?.isFresh == true,
                  let saved = backgroundEngine.fixedCapturer.confirmedImage,
                  let meta = backgroundEngine.activeMetadata {
            backgroundEngine.lighting.update(saved: saved, metadataID: meta.id, liveFrame: liveFrame, maskCanonical: maskArray, now: now)
        }

        let resolvedBG = backgroundEngine.resolveRenderBackground(
            now: now, attitude: sensor.quaternion,
            arTransform: activeSpatialTransform, spatialTracking: spatialTracking
        )
        let effectParams = effectEngine.computeParameters(
            now: now, enabled: settings.enabled, backgroundReady: resolvedBG != nil,
            disappearSeconds: settings.disappearDuration, appearSeconds: settings.appearDuration,
            completeHide: settings.completeHide || backgroundEngine.dynamicPlayer != nil,
            glow: settings.glowIntensity, particleIntensity: settings.particleIntensity * plan.particleScale
        )

        stateLock.lock()
        let switching = isSwitchingCamera
        stateLock.unlock()

        let decision = privacyGuard.decideOutput(
            effectState: effectParams.phase,
            completeHide: settings.completeHide || backgroundEngine.dynamicPlayer != nil,
            backgroundHealth: health,
            hasValidBackgroundPixels: resolvedBG != nil,
            isSwitchingCamera: switching,
            spatialConfidenceReliable: captureMode != .spatial || spatialTracking == .normal
        )

        let composited = compositor.composite(
            liveFrame: liveFrame, backgroundFrame: resolvedBG, maskCanonical: maskArray,
            decision: decision, params: effectParams, effectEngine: effectEngine,
            completeHide: settings.completeHide || backgroundEngine.dynamicPlayer != nil,
            privacyLocked: privacyGuard.isLocked
        )

        if isRecordingVideo {
            videoExporter.appendCompositedFrame(composited, timestampSeconds: now)
        }

        let finished = ProcessInfo.processInfo.systemUptime
        performanceMonitor.recordFrame(
            finishedAt: finished, capturedAt: captured.timestamp,
            inferenceMs: inferenceMs, droppedInSlot: latestFrameSlot.consumeDroppedCount()
        )
        let perfSnapshot = performanceMonitor.snapshot(activeInferenceWidth: plan.inferenceWidth, effectiveSegmentationEvery: plan.segmentationEvery)
        let cgOut = repository.makeCGImage(from: composited)

        DispatchQueue.main.async {
            self.previewImage = cgOut
            self.backgroundHealth = health
            self.teleportState = self.effectEngine.state
            self.isPrivacyLocked = self.privacyGuard.isLocked
            self.gestureLabel = "\(gestureStatus.label) • \(observation.reason)"
            self.gestureProgress = self.privacyGuard.isLocked ? 0 : gestureStatus.progress
            self.gestureScore = gestureStatus.score
            self.metrics = perfSnapshot
            if let scan = self.backgroundEngine.inPlaceScanner?.preview {
                self.inPlacePreview = scan
                self.inPlacePreviewImage = self.repository.makeCGImage(from: scan.previewImage)
            }
            if let pano = self.backgroundEngine.panoramaScanner?.preview {
                self.panoramaPreview = pano
                self.panoramaPreviewImage = self.repository.makeCGImage(from: pano.previewAtlas)
            }
            if let dyn = self.backgroundEngine.dynamicRecorder?.progress {
                self.dynamicProgress = dyn
            }
        }
        frameIndex &+= 1
    }

    func updateConfirmedPreviewUI() {
        let img = backgroundEngine.fixedCapturer.confirmedImage
        let meta = backgroundEngine.activeMetadata
        let cg = img.flatMap { repository.makeCGImage(from: $0) }
        DispatchQueue.main.async {
            self.confirmedBackgroundPreview = cg
            self.confirmedMetadata = meta
            self.backgroundHealth = self.backgroundEngine.activeHealth
            self.pendingCandidatePreview = nil
        }
    }

    func refreshRememberedStatus() {
        guard let dev = selectedDevice else { return }
        hasRememberedForCurrentCamera = repository.hasRememberedBackground(
            cameraUniqueID: dev.id, position: dev.position, lens: dev.lensKind, orientation: currentOrientation
        )
    }

    private func pixelFrame(from buffer: CVPixelBuffer, width: Int, height: Int, timestamp: TimeInterval) -> PixelFrame {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            return PixelFrame.solid(width: width, height: height, b: 0, g: 0, r: 0, timestamp: timestamp)
        }
        let strideBytes = CVPixelBufferGetBytesPerRow(buffer)
        let bw = min(width, CVPixelBufferGetWidth(buffer))
        let bh = min(height, CVPixelBufferGetHeight(buffer))
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let src = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<bh {
            let rowSrc = src + y * strideBytes
            let dstOffset = y * width * 4
            for x in 0..<(bw * 4) {
                bytes[dstOffset + x] = rowSrc[x]
            }
        }
        return PixelFrame(width: width, height: height, bgraData: bytes, timestamp: timestamp)
    }

    private func downsampleSafeMask160x90(mask: [Float], width: Int, height: Int) -> [Bool] {
        var safe = [Bool](repeating: true, count: 160 * 90)
        for y in 0..<90 {
            let sy = min(height - 1, (y * height) / 90)
            for x in 0..<160 {
                let sx = min(width - 1, (x * width) / 160)
                if mask[sy * width + sx] > 0.08 {
                    safe[y * 160 + x] = false
                }
            }
        }
        return safe
    }
}
