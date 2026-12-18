import CoreGraphics
import CoreImage
import ImageIO
import Foundation
import simd

public enum BackgroundIncompatibilityReason: Error, Equatable, Sendable {
    case cameraPositionChanged(expected: CameraPosition, actual: CameraPosition)
    case cameraDeviceChanged(expected: String, actual: String)
    case lensChanged(expected: CameraLensKind, actual: CameraLensKind)
    case orientationChanged(expected: CanonicalOrientation, actual: CanonicalOrientation)
    case resolutionChanged(expected: CGSize, actual: CGSize)
    case zoomChanged(expected: Double, actual: Double)
    case mirroringChanged(expected: Bool, actual: Bool)

    public var message: String {
        switch self {
        case .cameraPositionChanged(let exp, let act):
            return "Đã đổi từ \(exp.displayName) sang \(act.displayName)"
        case .cameraDeviceChanged:
            return "Thiết bị camera vật lý đã thay đổi"
        case .lensChanged(let exp, let act):
            return "Đã đổi ống kính từ \(exp.displayName) sang \(act.displayName)"
        case .orientationChanged(let exp, let act):
            return "Đã xoay hướng khung hình từ \(exp.displayName) sang \(act.displayName)"
        case .resolutionChanged(let exp, let act):
            return "Độ phân giải thay đổi từ \(Int(exp.width))x\(Int(exp.height)) sang \(Int(act.width))x\(Int(act.height))"
        case .zoomChanged(let exp, let act):
            return String(format: "Mức zoom thay đổi (%.2fx -> %.2fx)", exp, act)
        case .mirroringChanged:
            return "Trạng thái lật gương đã thay đổi"
        }
    }
}

/// Single source of truth for orientation, mirroring, and coordinate normalization
/// across input frames, face/hand landmarks, segmentation masks, backgrounds, and poses.
public struct OrientationNormalizer: Sendable {
    public init() {}

    /// Maps device camera position + target canonical orientation to the CGImagePropertyOrientation
    /// needed to rotate & mirror a raw landscape-right iOS camera sensor buffer into canonical top-left space.
    ///
    /// Note: iOS camera sensors natively deliver pixels in `.right` (90° CW needed for portrait).
    /// Front cameras are mirrored horizontally *once* here so Vision, Metal, and Background share
    /// the exact same canonical coordinate system without ever double-mirroring.
    public func canonicalSensorOrientation(
        for target: CanonicalOrientation,
        position: CameraPosition,
        mirrored: Bool
    ) -> CGImagePropertyOrientation {
        switch (target, mirrored) {
        case (.portrait, false):
            return position == .front ? .leftMirrored : .right
        case (.portrait, true):
            return position == .front ? .rightMirrored : .leftMirrored
        case (.portraitUpsideDown, false):
            return position == .front ? .rightMirrored : .left
        case (.portraitUpsideDown, true):
            return position == .front ? .leftMirrored : .rightMirrored
        case (.landscapeRight, false):
            return .up
        case (.landscapeRight, true):
            return .upMirrored
        case (.landscapeLeft, false):
            return .down
        case (.landscapeLeft, true):
            return .downMirrored
        }
    }

    /// Returns the CIImage orientation transform applied to raw sensor image so its extent starts at (0,0)
    /// in canonical top-left display orientation.
    public func normalizeCIImage(
        _ image: CIImage,
        target: CanonicalOrientation,
        position: CameraPosition,
        mirrored: Bool
    ) -> CIImage {
        let orientation = canonicalSensorOrientation(for: target, position: position, mirrored: mirrored)
        let oriented = image.oriented(orientation)
        let tx = -oriented.extent.origin.x
        let ty = -oriented.extent.origin.y
        return oriented.transformed(by: CGAffineTransform(translationX: tx, y: ty))
    }

    /// Returns canonical output dimensions given raw sensor dimensions and target orientation.
    public func canonicalSize(rawWidth: Int, rawHeight: Int, target: CanonicalOrientation) -> CGSize {
        let longSide = max(rawWidth, rawHeight)
        let shortSide = min(rawWidth, rawHeight)
        if target.isLandscape {
            return CGSize(width: longSide, height: shortSide)
        } else {
            return CGSize(width: shortSide, height: longSide)
        }
    }

    /// Converts an Apple Vision normalized point (origin at bottom-left of canonical oriented image)
    /// into canonical top-left normalized [0, 1] coordinates matching MediaPipe and PixelFrame.
    public func visionPointToCanonicalTopLeft(_ point: CGPoint) -> SIMD3<Float> {
        let x = Float(min(max(point.x, 0.0), 1.0))
        let y = Float(min(max(1.0 - point.y, 0.0), 1.0))
        return SIMD3<Float>(x, y, 0.0)
    }

    /// Transforms a normalized canonical [0, 1] point when rotating between two canonical orientations.
    public func transformNormalizedPoint(
        _ point: SIMD2<Float>,
        from source: CanonicalOrientation,
        to destination: CanonicalOrientation
    ) -> SIMD2<Float> {
        if source == destination { return point }
        // Convert source -> landscapeRight (0 deg), then 0 deg -> destination.
        let base: SIMD2<Float>
        switch source {
        case .landscapeRight:
            base = point
        case .portrait:
            base = SIMD2<Float>(point.y, 1.0 - point.x)
        case .landscapeLeft:
            base = SIMD2<Float>(1.0 - point.x, 1.0 - point.y)
        case .portraitUpsideDown:
            base = SIMD2<Float>(1.0 - point.y, point.x)
        }
        switch destination {
        case .landscapeRight:
            return base
        case .portrait:
            return SIMD2<Float>(1.0 - base.y, base.x)
        case .landscapeLeft:
            return SIMD2<Float>(1.0 - base.x, 1.0 - base.y)
        case .portraitUpsideDown:
            return SIMD2<Float>(base.y, 1.0 - base.x)
        }
    }

    /// Applies or removes horizontal mirror on canonical top-left normalized coordinate.
    public func mirrorNormalizedPoint(_ point: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2<Float>(1.0 - point.x, point.y)
    }

    /// Rotates/mirrors a canonical PixelFrame explicitly (used in tests and static background transforms).
    public func transformFrame(
        _ frame: PixelFrame,
        from source: CanonicalOrientation,
        to destination: CanonicalOrientation,
        flipHorizontal: Bool = false
    ) -> PixelFrame {
        var result = frame
        if flipHorizontal {
            var bytes = [UInt8](repeating: 0, count: frame.bgraData.count)
            for y in 0..<frame.height {
                for x in 0..<frame.width {
                    let srcIdx = (y * frame.width + x) * 4
                    let dstX = frame.width - 1 - x
                    let dstIdx = (y * frame.width + dstX) * 4
                    bytes[dstIdx] = frame.bgraData[srcIdx]
                    bytes[dstIdx + 1] = frame.bgraData[srcIdx + 1]
                    bytes[dstIdx + 2] = frame.bgraData[srcIdx + 2]
                    bytes[dstIdx + 3] = frame.bgraData[srcIdx + 3]
                }
            }
            result = PixelFrame(width: frame.width, height: frame.height, bgraData: bytes, timestamp: frame.timestamp)
        }
        if source == destination { return result }

        let targetSize = canonicalSize(rawWidth: result.width, rawHeight: result.height, target: destination)
        let outW = Int(targetSize.width)
        let outH = Int(targetSize.height)
        var outBytes = [UInt8](repeating: 0, count: outW * outH * 4)

        for y in 0..<outH {
            for x in 0..<outW {
                let normOut = SIMD2<Float>(
                    (Float(x) + 0.5) / Float(outW),
                    (Float(y) + 0.5) / Float(outH)
                )
                let normSrc = transformNormalizedPoint(normOut, from: destination, to: source)
                let sx = min(result.width - 1, max(0, Int(normSrc.x * Float(result.width))))
                let sy = min(result.height - 1, max(0, Int(normSrc.y * Float(result.height))))
                let srcIdx = (sy * result.width + sx) * 4
                let dstIdx = (y * outW + x) * 4
                outBytes[dstIdx] = result.bgraData[srcIdx]
                outBytes[dstIdx + 1] = result.bgraData[srcIdx + 1]
                outBytes[dstIdx + 2] = result.bgraData[srcIdx + 2]
                outBytes[dstIdx + 3] = result.bgraData[srcIdx + 3]
            }
        }
        return PixelFrame(width: outW, height: outH, bgraData: outBytes, timestamp: result.timestamp)
    }

    /// Verifies mask and background sizes match the canonical frame dimensions exactly.
    public func verifyAlignment(frameWidth: Int, frameHeight: Int, maskWidth: Int, maskHeight: Int, backgroundWidth: Int, backgroundHeight: Int) -> Bool {
        frameWidth == maskWidth && frameHeight == maskHeight && frameWidth == backgroundWidth && frameHeight == backgroundHeight
    }

    /// Enforces strict cross-camera and cross-orientation background compatibility.
    /// Never allows front camera backgrounds to be used on back camera or vice-versa.
    public func checkCompatibility(
        metadata: BackgroundMetadata,
        currentDeviceID: String,
        position: CameraPosition,
        lens: CameraLensKind,
        orientation: CanonicalOrientation,
        resolution: CGSize,
        zoomFactor: Double,
        isMirrored: Bool,
        zoomTolerance: Double = 0.03
    ) -> Result<Void, BackgroundIncompatibilityReason> {
        if metadata.cameraPosition != position {
            return .failure(.cameraPositionChanged(expected: metadata.cameraPosition, actual: position))
        }
        if !metadata.cameraUniqueID.isEmpty && !currentDeviceID.isEmpty && metadata.cameraUniqueID != currentDeviceID {
            return .failure(.cameraDeviceChanged(expected: metadata.cameraUniqueID, actual: currentDeviceID))
        }
        if metadata.lensKind != lens {
            return .failure(.lensChanged(expected: metadata.lensKind, actual: lens))
        }
        if metadata.orientation != orientation {
            return .failure(.orientationChanged(expected: metadata.orientation, actual: orientation))
        }
        if metadata.resolutionWidth != Int(resolution.width) || metadata.resolutionHeight != Int(resolution.height) {
            return .failure(.resolutionChanged(expected: metadata.size, actual: resolution))
        }
        if abs(metadata.zoomFactor - zoomFactor) > zoomTolerance {
            return .failure(.zoomChanged(expected: metadata.zoomFactor, actual: zoomFactor))
        }
        if metadata.isMirrored != isMirrored {
            return .failure(.mirroringChanged(expected: metadata.isMirrored, actual: isMirrored))
        }
        return .success(())
    }
}
