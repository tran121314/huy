import CoreGraphics
import Foundation
import simd

/// Physical camera position on iPhone. Front and back cameras use separate coordinate spaces.
public enum CameraPosition: String, Codable, CaseIterable, Sendable {
    case front
    case back

    public var displayName: String {
        switch self {
        case .front: return "Camera trước"
        case .back: return "Camera sau"
        }
    }

    public var defaultMirrored: Bool {
        self == .front
    }
}

/// Physical lens kind so switching lenses invalidates incompatible backgrounds.
public enum CameraLensKind: String, Codable, CaseIterable, Sendable {
    case trueDepth
    case ultraWide
    case wide
    case telephoto

    public var displayName: String {
        switch self {
        case .trueDepth: return "TrueDepth"
        case .ultraWide: return "0.5x Ultra Wide"
        case .wide: return "1x Wide"
        case .telephoto: return "Telephoto"
        }
    }
}

/// Canonical display/processing orientation shared across frames, masks, landmarks, and backgrounds.
public enum CanonicalOrientation: String, Codable, CaseIterable, Sendable {
    case portrait
    case portraitUpsideDown
    case landscapeLeft
    case landscapeRight

    public var isLandscape: Bool {
        self == .landscapeLeft || self == .landscapeRight
    }

    public var displayName: String {
        switch self {
        case .portrait: return "Dọc"
        case .portraitUpsideDown: return "Dọc ngược"
        case .landscapeLeft: return "Ngang trái"
        case .landscapeRight: return "Ngang phải"
        }
    }
}

/// Codable 3x3 camera intrinsics matrix plus calibration dimensions.
public struct CameraIntrinsicsMatrix: Codable, Equatable, Sendable {
    public var columns: [Float]
    public var referenceWidth: Int
    public var referenceHeight: Int

    public init(matrix: simd_float3x3, referenceWidth: Int, referenceHeight: Int) {
        self.columns = [
            matrix.columns.0.x, matrix.columns.0.y, matrix.columns.0.z,
            matrix.columns.1.x, matrix.columns.1.y, matrix.columns.1.z,
            matrix.columns.2.x, matrix.columns.2.y, matrix.columns.2.z
        ]
        self.referenceWidth = referenceWidth
        self.referenceHeight = referenceHeight
    }

    public var simdMatrix: simd_float3x3 {
        guard columns.count == 9 else { return matrix_identity_float3x3 }
        return simd_float3x3(
            SIMD3<Float>(columns[0], columns[1], columns[2]),
            SIMD3<Float>(columns[3], columns[4], columns[5]),
            SIMD3<Float>(columns[6], columns[7], columns[8])
        )
    }

    public var focalLengthX: Float { columns.count == 9 ? columns[0] : 0 }
    public var focalLengthY: Float { columns.count == 9 ? columns[4] : 0 }
}

/// Background acquisition and rendering mode.
public enum BackgroundCaptureMode: String, Codable, CaseIterable, Sendable {
    case fixed
    case inPlaceScan
    case panorama
    case spatial
    case dynamicLoop

    public var displayName: String {
        switch self {
        case .fixed: return "Cố định (Fixed)"
        case .inPlaceScan: return "Quét tại chỗ"
        case .panorama: return "Quét toàn cảnh"
        case .spatial: return "Không gian 3D/2.5D"
        case .dynamicLoop: return "Nền động 5 giây"
        }
    }
}

/// Health and usability status of the active background model.
public enum BackgroundHealthState: Equatable, Sendable {
    case missing
    case capturing(String)
    case valid
    case lightingAdjusted(offset: Int)
    case warning(String)
    case stale(String)
    case incompatible(String)

    public var isUsableForPrivacy: Bool {
        switch self {
        case .valid, .lightingAdjusted, .warning:
            return true
        case .missing, .capturing, .stale, .incompatible:
            return false
        }
    }

    public var isStale: Bool {
        if case .stale = self { return true }
        return false
    }

    public var label: String {
        switch self {
        case .missing: return "Chưa có nền"
        case .capturing(let detail): return detail
        case .valid: return "Nền hợp lệ"
        case .lightingAdjusted(let offset): return "Thích nghi sáng (\(offset >= 0 ? "+" : "")\(offset))"
        case .warning(let msg): return msg
        case .stale(let reason): return "Nền cũ (STALE): \(reason)"
        case .incompatible(let reason): return "Không tương thích: \(reason)"
        }
    }
}

/// Mandatory metadata stored alongside every captured or scanned background.
public struct BackgroundMetadata: Codable, Equatable, Sendable {
    public let id: UUID
    public let cameraUniqueID: String
    public let cameraPosition: CameraPosition
    public let lensKind: CameraLensKind
    public let resolutionWidth: Int
    public let resolutionHeight: Int
    public let zoomFactor: Double
    public let orientation: CanonicalOrientation
    public let isMirrored: Bool
    public let intrinsics: CameraIntrinsicsMatrix?
    public let captureDate: Date
    public let sessionID: UUID
    public let mode: BackgroundCaptureMode
    public let hasLiDAR: Bool

    public init(
        id: UUID = UUID(),
        cameraUniqueID: String,
        cameraPosition: CameraPosition,
        lensKind: CameraLensKind,
        resolutionWidth: Int,
        resolutionHeight: Int,
        zoomFactor: Double,
        orientation: CanonicalOrientation,
        isMirrored: Bool,
        intrinsics: CameraIntrinsicsMatrix? = nil,
        captureDate: Date = Date(),
        sessionID: UUID = UUID(),
        mode: BackgroundCaptureMode = .fixed,
        hasLiDAR: Bool = false
    ) {
        self.id = id
        self.cameraUniqueID = cameraUniqueID
        self.cameraPosition = cameraPosition
        self.lensKind = lensKind
        self.resolutionWidth = resolutionWidth
        self.resolutionHeight = resolutionHeight
        self.zoomFactor = zoomFactor
        self.orientation = orientation
        self.isMirrored = isMirrored
        self.intrinsics = intrinsics
        self.captureDate = captureDate
        self.sessionID = sessionID
        self.mode = mode
        self.hasLiDAR = hasLiDAR
    }

    public var size: CGSize {
        CGSize(width: resolutionWidth, height: resolutionHeight)
    }
}

/// Core 4-state Instant Transmission machine matching desktop animecam/effects/instant.py.
public enum TeleportState: String, Codable, Equatable, Sendable {
    case visible = "VISIBLE"
    case disappearing = "DISAPPEARING"
    case hidden = "HIDDEN"
    case appearing = "APPEARING"

    public var displayName: String {
        switch self {
        case .visible: return "Đang hiển thị"
        case .disappearing: return "Đang biến mất"
        case .hidden: return "Đã ẩn"
        case .appearing: return "Đang xuất hiện"
        }
    }
}

public enum ProcessingQuality: Int, Codable, CaseIterable, Sendable {
    case smooth = 1
    case balanced = 2
    case powerSaver = 3

    public var displayName: String {
        switch self {
        case .smooth: return "Mượt (Mỗi frame)"
        case .balanced: return "Cân bằng (1/2)"
        case .powerSaver: return "Tiết kiệm (1/3)"
        }
    }
}

/// Runtime telemetry snapshot published to UI without queueing frames.
public struct PipelineMetrics: Equatable, Sendable {
    public var fps: Double
    public var inferenceMs: Double
    public var latencyMs: Double
    public var droppedFrames: Int
    public var memoryMB: Double
    public var thermalLevel: String
    public var activeInferenceWidth: Int
    public var effectiveSegmentationEvery: Int

    public init(
        fps: Double = 0,
        inferenceMs: Double = 0,
        latencyMs: Double = 0,
        droppedFrames: Int = 0,
        memoryMB: Double = 0,
        thermalLevel: String = "Bình thường",
        activeInferenceWidth: Int = 640,
        effectiveSegmentationEvery: Int = 1
    ) {
        self.fps = fps
        self.inferenceMs = inferenceMs
        self.latencyMs = latencyMs
        self.droppedFrames = droppedFrames
        self.memoryMB = memoryMB
        self.thermalLevel = thermalLevel
        self.activeInferenceWidth = activeInferenceWidth
        self.effectiveSegmentationEvery = effectiveSegmentationEvery
    }
}

/// Compact representation of a lightweight BGRA 8-bit frame in canonical top-left coordinates.
public struct PixelFrame: Sendable {
    public let width: Int
    public let height: Int
    public var bgraData: [UInt8]
    public let timestamp: TimeInterval

    public init(width: Int, height: Int, bgraData: [UInt8], timestamp: TimeInterval = 0) {
        precondition(width > 0 && height > 0)
        precondition(bgraData.count == width * height * 4)
        self.width = width
        self.height = height
        self.bgraData = bgraData
        self.timestamp = timestamp
    }

    public static func solid(width: Int, height: Int, b: UInt8, g: UInt8, r: UInt8, a: UInt8 = 255, timestamp: TimeInterval = 0) -> PixelFrame {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = b
            bytes[i + 1] = g
            bytes[i + 2] = r
            bytes[i + 3] = a
        }
        return PixelFrame(width: width, height: height, bgraData: bytes, timestamp: timestamp)
    }

    public func pixel(x: Int, y: Int) -> (b: UInt8, g: UInt8, r: UInt8, a: UInt8) {
        let idx = (y * width + x) * 4
        return (bgraData[idx], bgraData[idx + 1], bgraData[idx + 2], bgraData[idx + 3])
    }
}
