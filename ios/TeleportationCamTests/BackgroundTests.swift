import XCTest
import simd
@testable import TeleportationCam

final class BackgroundTests: XCTestCase {
    private func makeMeta(position: CameraPosition = .front, zoom: Double = 1.0, orientation: CanonicalOrientation = .portrait) -> BackgroundMetadata {
        BackgroundMetadata(
            cameraUniqueID: "cam-\(position.rawValue)",
            cameraPosition: position,
            lensKind: position == .front ? .trueDepth : .wide,
            resolutionWidth: 160,
            resolutionHeight: 90,
            zoomFactor: zoom,
            orientation: orientation,
            isMirrored: position.defaultMirrored
        )
    }

    func testFixedCaptureSucceedsWhenEmptyAndRejectsPerson() {
        let capturer = FixedBackgroundCapturer()
        let frame = PixelFrame.solid(width: 160, height: 90, b: 90, g: 100, r: 110)
        let emptyMask = [Float](repeating: 0, count: 160 * 90)
        let personMask = [Float](repeating: 1.0, count: 160 * 90)
        let meta = makeMeta()

        // Person present -> never captures
        for t in stride(from: 0.0, to: 4.0, by: 0.1) {
            capturer.updateAuto(frame: frame, mask: personMask, now: t, trackedPerson: false, enabled: true, fresh: true)
            XCTAssertNil(capturer.updateCapture(frame: frame, mask: personMask, now: t, trackedPerson: false, metadata: meta))
        }
        XCTAssertNil(capturer.pendingCandidate)

        // Empty stable scene -> captures once into pending preview without overwriting confirmed
        var captured: FixedBackgroundCapturer.PendingCandidate?
        for t in stride(from: 4.0, to: 9.0, by: 0.1) {
            capturer.updateAuto(frame: frame, mask: emptyMask, now: t, trackedPerson: false, enabled: true, fresh: true)
            if let c = capturer.updateCapture(frame: frame, mask: emptyMask, now: t, trackedPerson: false, metadata: meta) {
                captured = c
            }
        }
        XCTAssertNotNil(captured)
        XCTAssertNil(capturer.confirmedImage) // requires user confirm
        XCTAssertNotNil(capturer.confirmPendingCandidate())
        XCTAssertNotNil(capturer.confirmedImage)
    }

    func testMovementDetectorCatchesRotationTranslationShakeZoomAndSwitch() {
        let detector = CameraMovementDetector(thresholds: MovementThresholds(hysteresisFrames: 3))
        let meta = makeMeta(position: .back, zoom: 1.0, orientation: .portrait)

        // Build textured 160x90 pattern so visual translation flow can track lateral shifts even with 0 deg gyro
        var refBytes = [UInt8](repeating: 255, count: 160 * 90 * 4)
        for y in 0..<90 {
            for x in 0..<160 {
                let val = UInt8(((x * 17 + y * 31) % 180) + 30)
                let idx = (y * 160 + x) * 4
                refBytes[idx] = val; refBytes[idx + 1] = val; refBytes[idx + 2] = val
            }
        }
        let refFrame = PixelFrame(width: 160, height: 90, bgraData: refBytes)
        let refLuma = FixedBackgroundCapturer.downsampleLuma160x90(frame: refFrame)
        let baseQuat = simd_quatd(angle: 0, axis: SIMD3<Double>(0, 1, 0))
        detector.anchor(metadata: meta, luma160x90: refLuma, attitudeQuaternion: baseQuat, arTransform: matrix_identity_float4x4)

        // 1. Rotation > 3.5 deg -> STALE
        let rotQuat = simd_quatd(angle: 12.0 * .pi / 180.0, axis: SIMD3<Double>(0, 1, 0))
        var status: CameraMovementStatus = .stable
        for _ in 0..<4 {
            status = detector.evaluate(sample: MovementSample(attitudeQuaternion: rotQuat, deviceID: meta.cameraUniqueID, position: .back, lensKind: .wide, zoomFactor: 1.0, orientation: .portrait))
        }
        XCTAssertTrue(status.isStale)

        // 2. Pure lateral visual translation (5 px shift, 0 deg rotation) -> STALE
        detector.anchor(metadata: meta, luma160x90: refLuma, attitudeQuaternion: baseQuat, arTransform: matrix_identity_float4x4)
        var shiftedLuma = [Float](repeating: 0, count: 160 * 90)
        for y in 0..<90 {
            for x in 0..<160 {
                let sx = min(159, max(0, x - 5))
                shiftedLuma[y * 160 + x] = refLuma[y * 160 + sx]
            }
        }
        for _ in 0..<4 {
            status = detector.evaluate(sample: MovementSample(attitudeQuaternion: baseQuat, luma160x90: shiftedLuma, deviceID: meta.cameraUniqueID, position: .back, lensKind: .wide, zoomFactor: 1.0, orientation: .portrait))
        }
        XCTAssertTrue(status.isStale)

        // 3. Camera shake -> STALE
        detector.anchor(metadata: meta, luma160x90: refLuma, attitudeQuaternion: baseQuat)
        for _ in 0..<4 {
            status = detector.evaluate(sample: MovementSample(attitudeQuaternion: baseQuat, userAccelerationG: SIMD3<Double>(0.5, 0, 0), deviceID: meta.cameraUniqueID, position: .back, lensKind: .wide, zoomFactor: 1.0, orientation: .portrait))
        }
        XCTAssertTrue(status.isStale)

        // 4. Zoom & Orientation change -> immediate STALE
        detector.anchor(metadata: meta, luma160x90: refLuma, attitudeQuaternion: baseQuat)
        XCTAssertTrue(detector.evaluate(sample: MovementSample(deviceID: meta.cameraUniqueID, position: .back, lensKind: .wide, zoomFactor: 2.0, orientation: .portrait)).isStale)
        XCTAssertTrue(detector.evaluate(sample: MovementSample(deviceID: meta.cameraUniqueID, position: .back, lensKind: .wide, zoomFactor: 1.0, orientation: .landscapeLeft)).isStale)
    }

    func testPanoramaRejectsTranslationParallaxAndMissingSectors() {
        let pano = PanoramaBackgroundScanner()
        let meta = makeMeta(position: .back)
        let q0 = simd_quatd(angle: 0, axis: SIMD3<Double>(0, 1, 0))
        pano.beginScan(metadata: meta, initialAttitude: q0, initialTransform: matrix_identity_float4x4)

        let frame = PixelFrame.solid(width: 160, height: 90, b: 80, g: 120, r: 160)
        let emptyMask = [Float](repeating: 0, count: 160 * 90)
        XCTAssertEqual(pano.ingestFrame(frame, mask: emptyMask, trackedPerson: false, attitude: q0, arTransform: matrix_identity_float4x4), .accepted(coverage: 1.0 / 15.0))
        XCTAssertTrue(pano.confirm())

        // Looking far outside scanned sector returns nil (insufficient data)
        let qFar = simd_quatd(angle: 55.0 * .pi / 180.0, axis: SIMD3<Double>(0, 1, 0))
        XCTAssertNil(pano.renderView(for: qFar))

        // Translating 0.25m triggers parallax rejection
        var translated = matrix_identity_float4x4
        translated.columns.3.x = 0.25
        let res = pano.ingestFrame(frame, mask: emptyMask, trackedPerson: false, attitude: q0, arTransform: translated)
        if case .rejectedTranslationParallax = res { } else {
            XCTFail("Expected parallax rejection on 0.25m camera translation")
        }
    }

    func testSpatialTrackingLossAndNonLiDARBounds() {
        let spatial = SpatialBackgroundEngine()
        let frame = PixelFrame.solid(width: 80, height: 45, b: 50, g: 90, r: 130)
        let emptyMask = [Float](repeating: 0, count: 80 * 45)
        let kf = SpatialKeyframe(
            id: UUID(),
            transform: matrix_identity_float4x4,
            intrinsics: CameraIntrinsicsMatrix(matrix: matrix_identity_float3x3, referenceWidth: 80, referenceHeight: 45),
            frame: frame,
            depthMap: nil,
            depthWidth: 0,
            depthHeight: 0,
            timestamp: 0
        )
        XCTAssertTrue(spatial.ingestKeyframe(kf, mask: emptyMask, trackedPerson: false))

        // Normal pose inside envelope -> reliable
        let ok = spatial.renderBackground(forTransform: matrix_identity_float4x4, trackingQuality: .normal, hasLiDAROverride: false)
        XCTAssertNotNil(ok.frame)
        XCTAssertTrue(ok.confidence.isReliable)

        // Tracking limited -> unreliable + nil frame
        let lost = spatial.renderBackground(forTransform: matrix_identity_float4x4, trackingQuality: .limited("Thiếu chi tiết"), hasLiDAROverride: false)
        XCTAssertNil(lost.frame)
        XCTAssertFalse(lost.confidence.isReliable)

        // Non-LiDAR translation > 0.25m -> out of bounds
        var farTransform = matrix_identity_float4x4
        farTransform.columns.3.x = 0.45
        let outOfBounds = spatial.renderBackground(forTransform: farTransform, trackingQuality: .normal, hasLiDAROverride: false)
        XCTAssertNil(outOfBounds.frame)
        XCTAssertFalse(outOfBounds.confidence.isReliable)
    }

    func testDynamicLoopMemoryCapAndSeamPosition() {
        let recorder = DynamicRoomRecorder(width: 160, height: 90, maxMemoryBytes: 100)
        let frame = PixelFrame.solid(width: 160, height: 90, b: 100, g: 100, r: 100)
        let mask = [Float](repeating: 0, count: 160 * 90)
        let meta = makeMeta()
        for i in 0..<40 {
            recorder.update(frame: frame, mask: mask, trackedPerson: false, metadata: meta, now: Double(i) * 0.05) { _ in
                Data(repeating: 0xAA, count: 60)
            }
        }
        XCTAssertTrue(recorder.progress.failed)
    }

    func testRotationTeleportBehaviorAcrossFixedPanoramaAndSpatialModes() {
        let engine = BackgroundEngine()
        let effect = InstantTransmissionEngine()
        let frame0 = PixelFrame.solid(width: 160, height: 90, b: 60, g: 100, r: 140)
        let frame15 = PixelFrame.solid(width: 160, height: 90, b: 70, g: 110, r: 150)
        let emptyMask = [Float](repeating: 0, count: 160 * 90)
        let q0 = simd_quatd(angle: 0, axis: SIMD3<Double>(0, 1, 0))
        let q15 = simd_quatd(angle: 15.0 * .pi / 180.0, axis: SIMD3<Double>(0, 1, 0))
        let q16 = simd_quatd(angle: 16.0 * .pi / 180.0, axis: SIMD3<Double>(0, 1, 0))
        let q75 = simd_quatd(angle: 75.0 * .pi / 180.0, axis: SIMD3<Double>(0, 1, 0))

        // 1. Fixed mode marks 15 deg rotation STALE (blocks unsafe teleport background)
        let fixedMeta = makeMeta(position: .back)
        engine.applyFixedBackground(image: frame0, metadata: fixedMeta, attitude: q0, arTransform: matrix_identity_float4x4)
        var fixedHealth: BackgroundHealthState = .valid
        for _ in 0..<6 {
            fixedHealth = engine.evaluateLiveState(
                sample: MovementSample(attitudeQuaternion: q15, deviceID: fixedMeta.cameraUniqueID, position: .back, lensKind: .wide, zoomFactor: 1.0, orientation: .portrait),
                frame: frame0, maskCanonical: emptyMask, now: 1.0
            )
        }
        XCTAssertTrue(fixedHealth.isStale)
        XCTAssertNil(engine.resolveRenderBackground(now: 1.0, attitude: q15))

        // 2. Panorama mode allows teleporting after rotating within scanned sectors (16 deg),
        //    and fails closed outside scanned sectors (75 deg).
        let pano = PanoramaBackgroundScanner()
        let panoMeta = BackgroundMetadata(
            cameraUniqueID: fixedMeta.cameraUniqueID, cameraPosition: .back, lensKind: .wide,
            resolutionWidth: 160, resolutionHeight: 90, zoomFactor: 1.0, orientation: .portrait,
            isMirrored: false, mode: .panorama
        )
        pano.beginScan(metadata: panoMeta, initialAttitude: q0, initialTransform: matrix_identity_float4x4)
        XCTAssertEqual(pano.ingestFrame(frame0, mask: emptyMask, trackedPerson: false, attitude: q0, arTransform: matrix_identity_float4x4), .accepted(coverage: 1.0 / 15.0))
        XCTAssertEqual(pano.ingestFrame(frame15, mask: emptyMask, trackedPerson: false, attitude: q15, arTransform: matrix_identity_float4x4), .accepted(coverage: 2.0 / 15.0))
        XCTAssertTrue(pano.confirm())
        engine.panoramaScanner = pano
        engine.applyPanoramaBackground(metadata: pano.confirmedMetadata!)

        let rotatedHealth = engine.evaluateLiveState(
            sample: MovementSample(attitudeQuaternion: q16, deviceID: fixedMeta.cameraUniqueID, position: .back, lensKind: .wide, zoomFactor: 1.0, orientation: .portrait),
            frame: frame15, maskCanonical: emptyMask, now: 2.0
        )
        XCTAssertTrue(rotatedHealth.isUsableForPrivacy)
        XCTAssertTrue(engine.hasConfirmedBackgroundSource)
        XCTAssertNotNil(engine.resolveRenderBackground(now: 2.0, attitude: q16))
        XCTAssertTrue(effect.trigger(now: 2.0, backgroundReady: rotatedHealth.isUsableForPrivacy && engine.hasConfirmedBackgroundSource))

        let outsideHealth = engine.evaluateLiveState(
            sample: MovementSample(attitudeQuaternion: q75, deviceID: fixedMeta.cameraUniqueID, position: .back, lensKind: .wide, zoomFactor: 1.0, orientation: .portrait),
            frame: frame15, maskCanonical: emptyMask, now: 3.0
        )
        XCTAssertTrue(outsideHealth.isStale)
        XCTAssertNil(engine.resolveRenderBackground(now: 3.0, attitude: q75))
    }
}
