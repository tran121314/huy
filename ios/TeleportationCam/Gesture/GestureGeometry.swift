import CoreGraphics
import Foundation
import simd

/// Rotated forehead region derived from dynamic face landmarks (never fixed screen coordinates).
public struct ForeheadRegion: Equatable, Sendable {
    public let center: SIMD2<Float>
    public let across: SIMD2<Float>
    public let down: SIMD2<Float>
    public let radiusX: Float
    public let radiusY: Float
    public let faceWidth: Float
    public let faceHeight: Float

    public init(
        center: SIMD2<Float>,
        across: SIMD2<Float>,
        down: SIMD2<Float>,
        radiusX: Float,
        radiusY: Float,
        faceWidth: Float,
        faceHeight: Float
    ) {
        self.center = center
        self.across = across
        self.down = down
        self.radiusX = radiusX
        self.radiusY = radiusY
        self.faceWidth = faceWidth
        self.faceHeight = faceHeight
    }
}

public struct GestureObservation: Sendable {
    /// nil means tracking unknown; 0 means an observed non-gesture.
    public let score: Double?
    public let reason: String
    public let hands: [[SIMD3<Float>]]
    public let faceLandmarks: [SIMD3<Float>]?
    public let forehead: ForeheadRegion?
    public let inputWidth: Int
    public let inputHeight: Int

    public init(
        score: Double?,
        reason: String,
        hands: [[SIMD3<Float>]] = [],
        faceLandmarks: [SIMD3<Float>]? = nil,
        forehead: ForeheadRegion? = nil,
        inputWidth: Int = 0,
        inputHeight: Int = 0
    ) {
        self.score = score
        self.reason = reason
        self.hands = hands
        self.faceLandmarks = faceLandmarks
        self.forehead = forehead
        self.inputWidth = inputWidth
        self.inputHeight = inputHeight
    }

    public var hasTrackedPerson: Bool {
        !hands.isEmpty || faceLandmarks != nil || forehead != nil
    }
}

/// Exact iOS port of `animecam/tracking.py` `gesture_geometry`:
/// - Supports up to 2 hands with 21 landmarks each in canonical normalized [0,1] top-left coordinates.
/// - Derives forehead axis/ellipse dynamically from face landmarks (MediaPipe 478 OR Apple Vision face contour/brows).
/// - Validates extended index & middle fingers, curled ring & pinky fingers, and fingertip proximity.
public enum GestureGeometry {
    public static func evaluate(
        hands: [[SIMD3<Float>]],
        faceLandmarks: [SIMD3<Float>]?,
        explicitForehead: ForeheadRegion? = nil,
        width: Int,
        height: Int,
        sensitivity: Double = 0.5
    ) -> GestureObservation {
        let w = Float(width)
        let h = Float(height)
        guard w > 0, h > 0 else {
            return GestureObservation(score: nil, reason: "Kích thước khung hình không hợp lệ", hands: hands, faceLandmarks: faceLandmarks)
        }

        let resolvedForehead: ForeheadRegion?
        if let explicitForehead {
            resolvedForehead = explicitForehead
        } else if let face = faceLandmarks, face.count >= 455 {
            resolvedForehead = foreheadFromMediaPipe478(face, width: w, height: h, sensitivity: Float(sensitivity))
        } else {
            resolvedForehead = nil
        }

        guard let forehead = resolvedForehead else {
            return GestureObservation(score: nil, reason: "Chưa nhận được khuôn mặt", hands: hands, faceLandmarks: faceLandmarks)
        }

        if forehead.faceWidth < 35.0 || forehead.faceHeight < 45.0 {
            return GestureObservation(score: nil, reason: "Hãy đến gần camera hơn", hands: hands, faceLandmarks: faceLandmarks)
        }

        var bestScore: Double = 0.0
        var reason = "Đưa hai ngón tay lên trán"

        for hand in hands.prefix(2) {
            guard hand.count == 21 else { continue }
            var finiteOK = true
            for p in hand {
                if !p.x.isFinite || !p.y.isFinite {
                    finiteOK = false
                    break
                }
            }
            guard finiteOK else { continue }

            let pts = hand.map { SIMD3<Float>($0.x * w, $0.y * h, $0.z * w) }
            // Index (5,6,7,8) and Middle (9,10,11,12) must be extended
            guard isStraight(pts, mcp: 5, pip: 6, dip: 7, tip: 8),
                  isStraight(pts, mcp: 9, pip: 10, dip: 11, tip: 12) else {
                reason = "Duỗi thẳng ngón trỏ và ngón giữa"
                continue
            }
            // Ring (13..16) and Pinky (17..20) must be curled
            if isStraight(pts, mcp: 13, pip: 14, dip: 15, tip: 16) ||
               isStraight(pts, mcp: 17, pip: 18, dip: 19, tip: 20) {
                reason = "Gập ngón áp út và ngón út"
                continue
            }

            let tip8 = SIMD2<Float>(pts[8].x, pts[8].y)
            let tip12 = SIMD2<Float>(pts[12].x, pts[12].y)
            if simd_distance(tip8, tip12) > forehead.faceWidth * 0.34 {
                reason = "Đặt hai đầu ngón tay gần nhau"
                continue
            }

            let d8 = tip8 - forehead.center
            let d12 = tip12 - forehead.center
            let r8 = hypot(simd_dot(d8, forehead.across) / forehead.radiusX, simd_dot(d8, forehead.down) / forehead.radiusY)
            let r12 = hypot(simd_dot(d12, forehead.across) / forehead.radiusX, simd_dot(d12, forehead.down) / forehead.radiusY)
            let dist = Double(max(r8, r12))
            let score = min(1.0, max(0.0, 1.4 - dist * 0.65))
            if score > bestScore {
                bestScore = score
                reason = score >= 0.68 ? "Giữ nguyên tư thế" : "Đưa đầu ngón tay sát trán hơn"
            }
        }

        return GestureObservation(
            score: bestScore,
            reason: reason,
            hands: hands,
            faceLandmarks: faceLandmarks,
            forehead: forehead,
            inputWidth: width,
            inputHeight: height
        )
    }

    public static func foreheadFromMediaPipe478(
        _ face: [SIMD3<Float>],
        width: Float,
        height: Float,
        sensitivity: Float
    ) -> ForeheadRegion? {
        guard face.count >= 455 else { return nil }
        let p10 = SIMD2<Float>(face[10].x * width, face[10].y * height)
        let p151 = SIMD2<Float>(face[151].x * width, face[151].y * height)
        let p152 = SIMD2<Float>(face[152].x * width, face[152].y * height)
        let p234 = SIMD2<Float>(face[234].x * width, face[234].y * height)
        let p454 = SIMD2<Float>(face[454].x * width, face[454].y * height)

        let vertical = p152 - p10
        let faceHeight = simd_length(vertical)
        let faceWidth = simd_length(p454 - p234)
        guard faceHeight > 1e-4, faceWidth > 1e-4 else { return nil }

        let down = vertical / faceHeight
        let across = SIMD2<Float>(down.y, -down.x)
        let center = (p10 + p151) * 0.5
        let rx = faceWidth * (0.30 + sensitivity * 0.18)
        let ry = faceHeight * (0.13 + sensitivity * 0.09)
        return ForeheadRegion(center: center, across: across, down: down, radiusX: rx, radiusY: ry, faceWidth: faceWidth, faceHeight: faceHeight)
    }

    /// Builds the dynamic rotated forehead ellipse from Apple Vision face geometry (top-left pixel coordinates).
    public static func foreheadFromVisionGeometry(
        topCenter: SIMD2<Float>,
        chinCenter: SIMD2<Float>,
        leftCheek: SIMD2<Float>,
        rightCheek: SIMD2<Float>,
        browMidpoint: SIMD2<Float>,
        sensitivity: Float
    ) -> ForeheadRegion? {
        let vertical = chinCenter - topCenter
        let faceHeight = simd_length(vertical)
        let faceWidth = simd_length(rightCheek - leftCheek)
        guard faceHeight > 1e-4, faceWidth > 1e-4 else { return nil }

        let down = vertical / faceHeight
        let across = SIMD2<Float>(down.y, -down.x)
        // Forehead center sits slightly above brow midpoint along face axis (-down)
        let center = browMidpoint - down * (faceHeight * 0.14)
        let rx = faceWidth * (0.30 + sensitivity * 0.18)
        let ry = faceHeight * (0.13 + sensitivity * 0.09)
        return ForeheadRegion(center: center, across: across, down: down, radiusX: rx, radiusY: ry, faceWidth: faceWidth, faceHeight: faceHeight)
    }

    private static func isStraight(_ pts: [SIMD3<Float>], mcp: Int, pip: Int, dip: Int, tip: Int) -> Bool {
        let a = pts[mcp] - pts[pip]
        let b = pts[tip] - pts[pip]
        let denom = max(simd_length(a) * simd_length(b), 1e-6)
        let cosine = min(1.0, max(-1.0, simd_dot(a, b) / denom))
        let angleDeg = acos(cosine) * 180.0 / .pi
        let reach = simd_length(pts[tip] - pts[0]) / max(simd_length(pts[pip] - pts[0]), 1e-6)
        return angleDeg > 148.0 && reach > 1.10
    }
}
