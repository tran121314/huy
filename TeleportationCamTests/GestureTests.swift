import XCTest
import simd
@testable import TeleportationCam

final class GestureTests: XCTestCase {
    private func makeFixturePose(scale: Float = 1.0, offset: SIMD2<Float> = .zero) -> (hand: [SIMD3<Float>], face: [SIMD3<Float>]) {
        var face = Array(repeating: SIMD3<Float>(0.5, 0.5, 0), count: 478)
        face[10] = SIMD3<Float>(0.5, 0.25, 0)
        face[151] = SIMD3<Float>(0.5, 0.32, 0)
        face[152] = SIMD3<Float>(0.5, 0.75, 0)
        face[234] = SIMD3<Float>(0.3, 0.5, 0)
        face[454] = SIMD3<Float>(0.7, 0.5, 0)

        var hand = Array(repeating: SIMD3<Float>(0.48, 0.6, 0), count: 21)
        hand[0] = SIMD3<Float>(0.48, 0.65, 0)
        let indexVals: [(Int, Float)] = [(5, 0.53), (6, 0.45), (7, 0.36), (8, 0.285)]
        for (idx, y) in indexVals { hand[idx] = SIMD3<Float>(0.48, y, 0) }
        let middleVals: [(Int, Float)] = [(9, 0.53), (10, 0.45), (11, 0.36), (12, 0.285)]
        for (idx, y) in middleVals { hand[idx] = SIMD3<Float>(0.52, y, 0) }
        let ringVals: [(Int, Float)] = [(13, 0.55), (14, 0.48), (15, 0.55), (16, 0.60)]
        for (idx, y) in ringVals { hand[idx] = SIMD3<Float>(0.55, y, 0) }
        let pinkyVals: [(Int, Float)] = [(17, 0.55), (18, 0.48), (19, 0.55), (20, 0.60)]
        for (idx, y) in pinkyVals { hand[idx] = SIMD3<Float>(0.58, y, 0) }

        hand = hand.map { SIMD3<Float>($0.x * scale + offset.x, $0.y * scale + offset.y, 0) }
        face = face.map { SIMD3<Float>($0.x * scale + offset.x, $0.y * scale + offset.y, 0) }
        return (hand, face)
    }

    func testValidGestureNormalizedAcrossResolutions() {
        let cases: [(Float, SIMD2<Float>, Int, Int)] = [
            (1.0, .zero, 1280, 720),
            (0.5, SIMD2<Float>(0.2, 0.1), 640, 480),
            (0.7, SIMD2<Float>(0.1, 0.1), 1920, 1080)
        ]
        for (scale, offset, w, h) in cases {
            let (hand, face) = makeFixturePose(scale: scale, offset: offset)
            let obs = GestureGeometry.evaluate(hands: [hand], faceLandmarks: face, width: w, height: h)
            XCTAssertNotNil(obs.score)
            XCTAssertGreaterThan(obs.score ?? 0, 0.9)
        }
    }

    func testWrongGestureOpenPalmDistantHandAndMissingFace() {
        var (hand, face) = makeFixturePose()
        // Extend ring finger -> open palm rejection
        let extendedY: [(Int, Float)] = [(13, 0.53), (14, 0.45), (15, 0.36), (16, 0.285)]
        for (idx, y) in extendedY { hand[idx].y = y }
        XCTAssertEqual(GestureGeometry.evaluate(hands: [hand], faceLandmarks: face, width: 1280, height: 720).score, 0)

        // Distant hand
        (hand, face) = makeFixturePose()
        hand = hand.map { SIMD3<Float>($0.x + 0.4, $0.y, $0.z) }
        XCTAssertEqual(GestureGeometry.evaluate(hands: [hand], faceLandmarks: face, width: 1280, height: 720).score, 0)

        // Missing face -> nil score (unknown tracking)
        XCTAssertNil(GestureGeometry.evaluate(hands: [hand], faceLandmarks: nil, width: 1280, height: 720).score)

        // Partial hand (< 21 landmarks) -> score 0
        let partial = Array(hand.prefix(12))
        XCTAssertEqual(GestureGeometry.evaluate(hands: [partial], faceLandmarks: face, width: 1280, height: 720).score, 0)
    }

    func testHeadRollTiltAcceptsRotatedForehead() {
        var (hand, face) = makeFixturePose()
        let theta = 28.0 * Float.pi / 180.0
        let c = cos(theta), s = sin(theta)
        func rotate(_ list: inout [SIMD3<Float>]) {
            for i in 0..<list.count {
                let px = list[i].x * 1280 - 640
                let py = list[i].y * 720 - 360
                let rx = c * px - s * py + 640
                let ry = s * px + c * py + 360
                list[i] = SIMD3<Float>(rx / 1280, ry / 720, 0)
            }
        }
        rotate(&hand)
        rotate(&face)
        let obs = GestureGeometry.evaluate(hands: [hand], faceLandmarks: face, width: 1280, height: 720)
        XCTAssertGreaterThan(obs.score ?? 0, 0.9)
    }

    func testHoldCooldownReleaseLatchAndTrackingLoss() {
        let gate = GestureStateMachine()
        // Under 0.5s hold -> no trigger
        for t in stride(from: 0.0, to: 0.45, by: 0.025) {
            XCTAssertFalse(gate.update(score: 1.0, now: t).triggered)
        }
        // Complete hold -> triggers exactly once
        var triggers = 0
        for t in stride(from: 0.45, to: 4.0, by: 0.025) {
            if gate.update(score: 1.0, now: t).triggered { triggers += 1 }
        }
        XCTAssertEqual(triggers, 1)

        // Tracking loss (nil) NEVER unlatches
        for t in stride(from: 4.0, to: 5.0, by: 0.025) {
            XCTAssertFalse(gate.update(score: nil, now: t).triggered)
        }
        for t in stride(from: 5.0, to: 6.0, by: 0.025) {
            XCTAssertFalse(gate.update(score: 1.0, now: t).triggered)
        }

        // Lower hand (release >= 0.25s) -> rearms and triggers again
        for t in stride(from: 6.0, to: 6.5, by: 0.025) {
            _ = gate.update(score: 0.0, now: t)
        }
        var secondTriggers = 0
        for t in stride(from: 6.5, to: 7.5, by: 0.025) {
            if gate.update(score: 1.0, now: t).triggered { secondTriggers += 1 }
        }
        XCTAssertEqual(secondTriggers, 1)
    }

    func testShortOcclusionPreservesHoldAndStallNeverCredits() {
        let gate = GestureStateMachine()
        for t in stride(from: 0.0, to: 0.30, by: 0.025) {
            _ = gate.update(score: 1.0, now: t)
        }
        let beforeGap = gate.update(score: nil, now: 0.325).progress
        let endGap = gate.update(score: nil, now: 0.40).progress
        XCTAssertEqual(beforeGap, endGap, accuracy: 0.001)

        // Pipeline stall (10s jump) must reset instead of crediting 10s
        let stallGate = GestureStateMachine()
        _ = stallGate.update(score: 1.0, now: 0.0)
        XCTAssertFalse(stallGate.update(score: 1.0, now: 10.0).triggered)
        XCTAssertLessThan(stallGate.update(score: 1.0, now: 10.01).progress, 0.1)
    }
}