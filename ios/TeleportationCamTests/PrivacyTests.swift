import XCTest
@testable import TeleportationCam

final class PrivacyTests: XCTestCase {
    func testCompleteHideNeverLeaksLivePixelsEvenWhenMaskFailsOrNaN() {
        let bg = PixelFrame.solid(width: 64, height: 48, b: 15, g: 45, r: 90)
        let live = PixelFrame.solid(width: 64, height: 48, b: 240, g: 230, r: 220)
        let effect = InstantTransmissionEngine()
        let guardLock = PrivacyGuard(startHidden: false)
        let compositor = FrameCompositor()

        XCTAssertTrue(effect.trigger(now: 0.0, backgroundReady: true, quickExit: true))
        XCTAssertEqual(effect.state, .hidden)

        for maskVal: Float in [0.0, 0.15, 0.5, 1.0, Float.nan] {
            let mask = [Float](repeating: maskVal, count: 64 * 48)
            let params = effect.computeParameters(
                now: 1.0, enabled: true, backgroundReady: true,
                disappearSeconds: 0.5, appearSeconds: 0.35,
                completeHide: true, glow: 0.7, particleIntensity: 0.8
            )
            let decision = guardLock.decideOutput(
                effectState: params.phase,
                completeHide: true,
                backgroundHealth: .valid,
                hasValidBackgroundPixels: true,
                isSwitchingCamera: false
            )
            let out = compositor.composite(
                liveFrame: live, backgroundFrame: bg, maskCanonical: mask,
                decision: decision, params: params, effectEngine: effect,
                completeHide: true, privacyLocked: false
            )
            XCTAssertEqual(out.bgraData, bg.bgraData)
        }
    }

    func testFailClosedOutputsNeutralLockFrameWhenBackgroundMissingStaleOrSpatialLost() {
        let live = PixelFrame.solid(width: 64, height: 48, b: 255, g: 200, r: 100)
        let bg = PixelFrame.solid(width: 64, height: 48, b: 20, g: 30, r: 40)
        let expectedLock = PrivacyGuard.neutralLockFrame(width: 64, height: 48)
        let effect = InstantTransmissionEngine()
        let compositor = FrameCompositor()
        let guardLock = PrivacyGuard(startHidden: true)
        _ = effect.hide(backgroundReady: true)

        let failureCases: [(BackgroundHealthState, Bool, Bool, Bool)] = [
            (.missing, false, false, true),
            (.stale("Camera xoay"), true, false, true),
            (.incompatible("Đổi camera"), true, false, true),
            (.valid, true, true, true), // switching camera
            (.valid, true, false, false) // spatial confidence lost
        ]

        for (health, hasBG, switching, spatialOK) in failureCases {
            let params = effect.computeParameters(
                now: 0, enabled: false, backgroundReady: hasBG,
                disappearSeconds: 0.5, appearSeconds: 0.35,
                completeHide: false, glow: 0, particleIntensity: 0
            )
            let decision = guardLock.decideOutput(
                effectState: .hidden,
                completeHide: false,
                backgroundHealth: health,
                hasValidBackgroundPixels: hasBG,
                isSwitchingCamera: switching,
                spatialConfidenceReliable: spatialOK
            )
            let out = compositor.composite(
                liveFrame: live, backgroundFrame: hasBG ? bg : nil, maskCanonical: nil,
                decision: decision, params: params, effectEngine: effect,
                completeHide: false, privacyLocked: true
            )
            XCTAssertEqual(out.bgraData, expectedLock.bgraData)
            XCTAssertNotEqual(out.bgraData, live.bgraData)
        }
    }
}