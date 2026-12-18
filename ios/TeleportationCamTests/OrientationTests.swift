import XCTest
import CoreGraphics
import simd
@testable import TeleportationCam

final class OrientationTests: XCTestCase {
    private let normalizer = OrientationNormalizer()

    func testAllFourOrientationsCanonicalDimensionsAndRoundTripPoints() {
        for orientation in CanonicalOrientation.allCases {
            let size = normalizer.canonicalSize(rawWidth: 1280, rawHeight: 720, target: orientation)
            if orientation.isLandscape {
                XCTAssertEqual(size, CGSize(width: 1280, height: 720))
            } else {
                XCTAssertEqual(size, CGSize(width: 720, height: 1280))
            }

            let pt = SIMD2<Float>(0.25, 0.70)
            let rotated = normalizer.transformNormalizedPoint(pt, from: .portrait, to: orientation)
            let roundTrip = normalizer.transformNormalizedPoint(rotated, from: orientation, to: .portrait)
            XCTAssertEqual(roundTrip.x, pt.x, accuracy: 1e-4)
            XCTAssertEqual(roundTrip.y, pt.y, accuracy: 1e-4)
        }
    }

    func testFrontMirroredVsBackNonMirroredSingleMirrorOnly() {
        // Front mirrored portrait uses .rightMirrored (single mirror), never double-mirrored
        let frontMirrored = normalizer.canonicalSensorOrientation(for: .portrait, position: .front, mirrored: true)
        let frontUnmirrored = normalizer.canonicalSensorOrientation(for: .portrait, position: .front, mirrored: false)
        let backNormal = normalizer.canonicalSensorOrientation(for: .portrait, position: .back, mirrored: false)
        XCTAssertNotEqual(frontMirrored, frontUnmirrored)
        XCTAssertEqual(backNormal, .right)

        // Vision bottom-left (0.2, 0.8) -> top-left (0.2, 0.2) without extra flip
        let topLeft = normalizer.visionPointToCanonicalTopLeft(CGPoint(x: 0.2, y: 0.8))
        XCTAssertEqual(topLeft.x, 0.2, accuracy: 1e-5)
        XCTAssertEqual(topLeft.y, 0.2, accuracy: 1e-5)
    }

    func testBackgroundTransformAndMaskAlignment() {
        var frame = PixelFrame.solid(width: 8, height: 4, b: 10, g: 20, r: 30)
        // Paint top-left pixel uniquely
        frame.bgraData[0] = 250; frame.bgraData[1] = 240; frame.bgraData[2] = 230
        let rotated = normalizer.transformFrame(frame, from: .landscapeRight, to: .portrait, flipHorizontal: false)
        XCTAssertEqual(rotated.width, 4)
        XCTAssertEqual(rotated.height, 8)
        XCTAssertTrue(normalizer.verifyAlignment(frameWidth: 720, frameHeight: 1280, maskWidth: 720, maskHeight: 1280, backgroundWidth: 720, backgroundHeight: 1280))
        XCTAssertFalse(normalizer.verifyAlignment(frameWidth: 720, frameHeight: 1280, maskWidth: 1280, maskHeight: 720, backgroundWidth: 720, backgroundHeight: 1280))
    }

    func testCrossCameraBackgroundIncompatibleAfterCameraSwitch() {
        let frontMeta = BackgroundMetadata(
            cameraUniqueID: "front-truedepth",
            cameraPosition: .front,
            lensKind: .trueDepth,
            resolutionWidth: 720,
            resolutionHeight: 1280,
            zoomFactor: 1.0,
            orientation: .portrait,
            isMirrored: true
        )
        let switchToBack = normalizer.checkCompatibility(
            metadata: frontMeta,
            currentDeviceID: "back-wide",
            position: .back,
            lens: .wide,
            orientation: .portrait,
            resolution: CGSize(width: 720, height: 1280),
            zoomFactor: 1.0,
            isMirrored: false
        )
        if case .success = switchToBack {
            XCTFail("Front camera background must never be accepted on back camera")
        }
    }
}