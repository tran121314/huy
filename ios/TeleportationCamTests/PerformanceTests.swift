import XCTest
@testable import TeleportationCam

final class PerformanceTests: XCTestCase {
    func testLatestFrameSlotDropsOldFramesWithoutUnboundedQueue() {
        let slot = LatestFrameSlot<Int>()
        for i in 1...100 {
            slot.store(i)
        }
        XCTAssertEqual(slot.take(), 100)
        XCTAssertEqual(slot.consumeDroppedCount(), 99)
        XCTAssertNil(slot.take())
    }

    func testPerformanceMonitorFPSEMAAndLatency() {
        let monitor = PerformanceMonitor()
        for i in 1...20 {
            let cap = Double(i) * (1.0 / 30.0)
            let fin = cap + 0.012
            monitor.recordFrame(finishedAt: fin, capturedAt: cap, inferenceMs: 8.5, droppedInSlot: 0)
        }
        let snap = monitor.snapshot(activeInferenceWidth: 640, effectiveSegmentationEvery: 1)
        XCTAssertEqual(snap.fps, 30.0, accuracy: 1.0)
        XCTAssertEqual(snap.latencyMs, 12.0, accuracy: 0.5)
        XCTAssertEqual(snap.inferenceMs, 8.5, accuracy: 0.1)
    }

    func testAdaptiveQualityScalesDownUnderThermalAndMemoryPressureWithoutBreakingPrivacy() {
        let controller = AdaptiveQualityController()
        let nominal = controller.computePlan(userQuality: .smooth, adaptiveEnabled: true, thermalState: .nominal, memoryPressure: false)
        let serious = controller.computePlan(userQuality: .smooth, adaptiveEnabled: true, thermalState: .serious, memoryPressure: false)
        let critical = controller.computePlan(userQuality: .smooth, adaptiveEnabled: true, thermalState: .critical, memoryPressure: true)

        XCTAssertEqual(nominal.inferenceWidth, 640)
        XCTAssertEqual(nominal.segmentationEvery, 1)
        XCTAssertLessThan(serious.inferenceWidth, nominal.inferenceWidth)
        XCTAssertGreaterThanOrEqual(serious.segmentationEvery, 2)
        XCTAssertEqual(critical.inferenceWidth, 320)
        XCTAssertEqual(critical.segmentationEvery, 3)

        // Privacy lock remains intact under critical thermal throttling
        let guardLock = PrivacyGuard(startHidden: true)
        let decision = guardLock.decideOutput(
            effectState: .visible,
            completeHide: true,
            backgroundHealth: .missing,
            hasValidBackgroundPixels: false,
            isSwitchingCamera: false
        )
        if case .neutralPrivacyLockFrame = decision { } else {
            XCTFail("Privacy lock must remain fail-closed regardless of adaptive quality scaling")
        }
    }
}