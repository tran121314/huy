import Foundation
import simd

public enum PrivacyRenderDecision: Equatable, Sendable {
    case passThroughLive
    case transitionEffect
    case confirmedBackground
    case neutralPrivacyLockFrame(reason: String)
}

/// Fail-Closed Privacy Lock Arbiter.
/// Enforces the cardinal guarantee:
/// - When `isLocked` OR (`effectState == .hidden && completeHide`), live camera pixels NEVER appear in output.
/// - When background is missing, STALE (camera moved), incompatible (lens/camera/orientation changed),
///   or Spatial/Panorama confidence is unreliable, falls back strictly to Neutral Lock Frame.
public final class PrivacyGuard: @unchecked Sendable {
    public private(set) var isLocked: Bool

    public init(startHidden: Bool = false) {
        self.isLocked = startHidden
    }

    public func lock() {
        isLocked = true
    }

    public func unlock() {
        isLocked = false
    }

    public func decideOutput(
        effectState: TeleportState,
        completeHide: Bool,
        backgroundHealth: BackgroundHealthState,
        hasValidBackgroundPixels: Bool,
        isSwitchingCamera: Bool,
        spatialConfidenceReliable: Bool = true
    ) -> PrivacyRenderDecision {
        let mustHide = isLocked || (effectState == .hidden && completeHide)
        if mustHide {
            if isSwitchingCamera {
                return .neutralPrivacyLockFrame(reason: "Đang chuyển camera — khóa bảo vệ")
            }
            if !hasValidBackgroundPixels || !backgroundHealth.isUsableForPrivacy || !spatialConfidenceReliable {
                return .neutralPrivacyLockFrame(reason: backgroundHealth.label)
            }
            return .confirmedBackground
        }

        if effectState == .visible {
            return .passThroughLive
        }

        // During DISAPPEARING / APPEARING / non-complete HIDDEN, background must still be usable
        if !hasValidBackgroundPixels || !backgroundHealth.isUsableForPrivacy || !spatialConfidenceReliable {
            return isLocked ? .neutralPrivacyLockFrame(reason: backgroundHealth.label) : .passThroughLive
        }
        return .transitionEffect
    }

    /// Generates the deterministic Neutral Privacy Lock Frame (dark slate RGB(30, 35, 42) + lock emblem).
    /// Never samples or stores any camera frame.
    public static func neutralLockFrame(width: Int, height: Int) -> PixelFrame {
        let bgB: UInt8 = 42, bgG: UInt8 = 35, bgR: UInt8 = 30
        let fgB: UInt8 = 172, fgG: UInt8 = 159, fgR: UInt8 = 145
        var frame = PixelFrame.solid(width: width, height: height, b: bgB, g: bgG, r: bgR)

        let cx = width / 2
        let cy = height / 2
        let r = max(4, min(width, height) / 28)
        let stroke = max(2, r / 4)

        for y in 0..<height {
            for x in 0..<width {
                let dx = x - cx
                let dy = y - cy
                // Shackle arc above body
                if dy <= 0 && dy >= -(r + stroke) {
                    let dist = hypot(Double(dx), Double(dy))
                    if abs(dist - Double(r)) <= Double(stroke) * 0.65 {
                        let idx = (y * width + x) * 4
                        frame.bgraData[idx] = fgB; frame.bgraData[idx + 1] = fgG; frame.bgraData[idx + 2] = fgR
                    }
                }
                // Lock body
                if abs(dx) <= (r * 3) / 2 && dy >= 0 && dy <= 2 * r {
                    let keyholeDist = hypot(Double(dx), Double(dy - r))
                    let idx = (y * width + x) * 4
                    if keyholeDist <= Double(max(2, r / 3)) {
                        frame.bgraData[idx] = bgB; frame.bgraData[idx + 1] = bgG; frame.bgraData[idx + 2] = bgR
                    } else {
                        frame.bgraData[idx] = fgB; frame.bgraData[idx + 1] = fgG; frame.bgraData[idx + 2] = fgR
                    }
                }
            }
        }
        return frame
    }
}
