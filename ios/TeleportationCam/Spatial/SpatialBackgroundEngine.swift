import ARKit
import CoreImage
import CoreVideo
import Foundation
import simd

public enum SpatialTrackingQuality: Equatable, Sendable {
    case notAvailable
    case normal
    case limited(String)
}

public struct SpatialPoseConfidence: Equatable, Sendable {
    public let isReliable: Bool
    public let nearestTranslationMeters: Double
    public let nearestAngleDegrees: Double
    public let estimatedCoverage: Double
    public let reason: String
}

/// Bounded pose-indexed keyframe + optional LiDAR mesh anchor record.
public struct SpatialKeyframe: Sendable {
    public let id: UUID
    public let transform: simd_float4x4
    public let intrinsics: CameraIntrinsicsMatrix
    public let frame: PixelFrame
    public let depthMap: [Float]?
    public let depthWidth: Int
    public let depthHeight: Int
    public let timestamp: TimeInterval

    public var position: SIMD3<Float> {
        SIMD3<Float>(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
    }

    public var forward: SIMD3<Float> {
        // ARKit camera looks along -Z in camera local coordinates
        let col = transform.columns.2
        return -simd_normalize(SIMD3<Float>(col.x, col.y, col.z))
    }
}

public struct SpatialMeshStats: Equatable, Sendable {
    public var anchorCount: Int
    public var vertexCount: Int
    public var faceCount: Int
    public var keyframeCount: Int
    public var estimatedMemoryMB: Double
    public var usesLiDAR: Bool
}

/// ARKit 6DoF Spatial Background Engine:
/// - LiDAR devices: enables ARWorldTrackingConfiguration with `.mesh` + `.sceneDepth`,
///   indexes clean keyframes + depth + ARMeshAnchor statistics within memory cap.
/// - Non-LiDAR devices: uses 6DoF camera poses + pose-indexed 2.5D keyframes + feature plane depth
///   and explicitly limits parallax/movement range without claiming full 3D mesh reconstruction.
public final class SpatialBackgroundEngine: NSObject, @unchecked Sendable {
    public let maxKeyframes: Int = 40
    public let maxMemoryBytes: Int = 48 * 1024 * 1024
    public let maxReliableTranslationMeters: Double = 0.25
    public let maxReliableAngleDegrees: Double = 16.0

    private let lock = NSLock()
    private var arSession: ARSession?
    private var capabilities: SpatialCapabilities = SpatialCapabilityChecker.current(for: .back)
    private var keyframes: [SpatialKeyframe] = []
    private var meshAnchors: [UUID: (vertices: Int, faces: Int)] = [:]
    private var currentTransform: simd_float4x4?
    private var currentTracking: SpatialTrackingQuality = .notAvailable
    private var isScanning: Bool = false
    private var isConfirmed: Bool = false
    private var confirmedMetadata: BackgroundMetadata?
    private var activeOrientation: CanonicalOrientation = .portrait
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let normalizer = OrientationNormalizer()
    private var arSequence: UInt64 = 0

    public var isActivelyScanning: Bool {
        lock.lock(); defer { lock.unlock() }; return isScanning
    }
    public var hasConfirmedScan: Bool {
        lock.lock(); defer { lock.unlock() }; return isConfirmed && !keyframes.isEmpty
    }

    public var onScanUpdated: ((SpatialMeshStats, SpatialTrackingQuality) -> Void)?
    public var onCapturedFrame: ((CapturedCameraFrame, simd_float4x4, [Float]?, Int, Int, SpatialTrackingQuality) -> Void)?

    public override init() {
        super.init()
    }

    public func currentCapabilities(for position: CameraPosition) -> SpatialCapabilities {
        SpatialCapabilityChecker.current(for: position)
    }

    public func startSession(orientation: CanonicalOrientation = .portrait) -> Bool {
        let caps = SpatialCapabilityChecker.current(for: .back)
        capabilities = caps
        guard caps.supportsWorldTracking else {
            currentTracking = .notAvailable
            return false
        }
        lock.lock()
        activeOrientation = orientation
        keyframes.removeAll()
        meshAnchors.removeAll()
        isConfirmed = false
        isScanning = true
        lock.unlock()

        let session = ARSession()
        session.delegate = self
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal, .vertical]
        #if !targetEnvironment(simulator)
        if caps.supportsLiDARMesh {
            config.sceneReconstruction = .mesh
        }
        if caps.supportsSceneDepth {
            config.frameSemantics.insert(.sceneDepth)
        }
        #endif
        session.run(config, options: [.resetTracking, .removeExistingAnchors])
        arSession = session
        return true
    }

    public func stopSession() {
        arSession?.pause()
        arSession = nil
        lock.lock()
        isScanning = false
        lock.unlock()
    }

    public func confirmScan(cameraUniqueID: String, lens: CameraLensKind, zoom: Double, resolution: CGSize) -> BackgroundMetadata? {
        lock.lock()
        defer { lock.unlock() }
        guard !keyframes.isEmpty else { return nil }
        isScanning = false
        isConfirmed = true
        let meta = BackgroundMetadata(
            cameraUniqueID: cameraUniqueID,
            cameraPosition: .back,
            lensKind: lens,
            resolutionWidth: Int(resolution.width),
            resolutionHeight: Int(resolution.height),
            zoomFactor: zoom,
            orientation: activeOrientation,
            isMirrored: false,
            intrinsics: keyframes.first?.intrinsics,
            mode: .spatial,
            hasLiDAR: capabilities.supportsLiDARMesh
        )
        confirmedMetadata = meta
        return meta
    }

    public func invalidate() {
        lock.lock()
        keyframes.removeAll()
        meshAnchors.removeAll()
        isConfirmed = false
        isScanning = false
        confirmedMetadata = nil
        lock.unlock()
    }

    /// Pure testable keyframe ingestion for unit tests and live ARSession frames.
    @discardableResult
    public func ingestKeyframe(
        _ keyframe: SpatialKeyframe,
        mask: [Float],
        trackedPerson: Bool,
        minTranslationSpacingMeters: Float = 0.08,
        minAngleSpacingDegrees: Float = 8.0
    ) -> Bool {
        guard FixedBackgroundCapturer.isSceneEmpty(mask: mask, trackedPerson: trackedPerson, strict: true) else {
            return false
        }
        lock.lock()
        defer { lock.unlock() }

        // Deduplicate dense poses so memory budget covers wider spatial volume
        for existing in keyframes {
            let dist = simd_distance(existing.position, keyframe.position)
            let dot = min(1.0, max(-1.0, simd_dot(existing.forward, keyframe.forward)))
            let angle = acos(dot) * 180.0 / .pi
            if dist < minTranslationSpacingMeters && angle < minAngleSpacingDegrees {
                return false
            }
        }

        if keyframes.count >= maxKeyframes || estimatedMemoryBytesLocked() >= maxMemoryBytes {
            // Prune oldest keyframe while keeping spatial anchors distributed
            if !keyframes.isEmpty {
                keyframes.removeFirst()
            }
        }
        keyframes.append(keyframe)
        return true
    }

    /// Evaluates pose confidence and renders the reprojected background from the nearest 6DoF keyframe.
    /// Returns nil when AR tracking is lost or camera moves outside scanned parallax envelope -> Fail-Closed.
    public func renderBackground(
        forTransform transform: simd_float4x4,
        trackingQuality: SpatialTrackingQuality,
        hasLiDAROverride: Bool? = nil
    ) -> (frame: PixelFrame?, confidence: SpatialPoseConfidence) {
        lock.lock()
        let frames = keyframes
        let lidar = hasLiDAROverride ?? capabilities.supportsLiDARMesh
        lock.unlock()

        guard trackingQuality == .normal else {
            return (nil, SpatialPoseConfidence(
                isReliable: false,
                nearestTranslationMeters: .infinity,
                nearestAngleDegrees: .infinity,
                estimatedCoverage: 0,
                reason: "Mất định vị không gian ARKit — cần giữ ổn định hoặc quét lại."
            ))
        }

        guard !frames.isEmpty else {
            return (nil, SpatialPoseConfidence(
                isReliable: false,
                nearestTranslationMeters: .infinity,
                nearestAngleDegrees: .infinity,
                estimatedCoverage: 0,
                reason: "Chưa có dữ liệu keyframe không gian."
            ))
        }

        let livePos = SIMD3<Float>(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
        let liveForward = -simd_normalize(SIMD3<Float>(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z))

        var best: SpatialKeyframe?
        var bestScore = Double.greatestFiniteMagnitude
        var bestDist = Double.greatestFiniteMagnitude
        var bestAngle = Double.greatestFiniteMagnitude

        for kf in frames {
            let dist = Double(simd_distance(livePos, kf.position))
            let dot = Double(min(1.0, max(-1.0, simd_dot(liveForward, kf.forward))))
            let angle = acos(dot) * 180.0 / .pi
            let score = dist * 45.0 + angle
            if score < bestScore {
                bestScore = score
                best = kf
                bestDist = dist
                bestAngle = angle
            }
        }

        guard let nearest = best else {
            return (nil, SpatialPoseConfidence(isReliable: false, nearestTranslationMeters: .infinity, nearestAngleDegrees: .infinity, estimatedCoverage: 0, reason: "Không tìm thấy keyframe phù hợp."))
        }

        // LiDAR devices tolerate wider parallax via depth/mesh reprojection; non-LiDAR tightens envelope
        let maxTrans = lidar ? maxReliableTranslationMeters * 1.6 : maxReliableTranslationMeters
        let maxAngle = lidar ? maxReliableAngleDegrees * 1.25 : maxReliableAngleDegrees

        if bestDist > maxTrans || bestAngle > maxAngle {
            let msg = lidar
                ? String(format: "Vượt vùng quét không gian (%.2f m / %.0f°) — hãy quét bổ sung.", bestDist, bestAngle)
                : String(format: "Thiết bị không LiDAR vượt giới hạn parallax (%.2f m / %.0f°) — cần quét thêm góc nhìn.", bestDist, bestAngle)
            return (nil, SpatialPoseConfidence(
                isReliable: false,
                nearestTranslationMeters: bestDist,
                nearestAngleDegrees: bestAngle,
                estimatedCoverage: 0.4,
                reason: msg
            ))
        }

        let warped = reprojectKeyframe(nearest, toTransform: transform)
        return (warped.frame, SpatialPoseConfidence(
            isReliable: warped.coverage >= 0.90,
            nearestTranslationMeters: bestDist,
            nearestAngleDegrees: bestAngle,
            estimatedCoverage: warped.coverage,
            reason: warped.coverage >= 0.90 ? "Không gian ổn định" : "Phát hiện vùng bị che khuất chưa có dữ liệu"
        ))
    }

    public func stats() -> SpatialMeshStats {
        lock.lock()
        defer { lock.unlock() }
        let totalVerts = meshAnchors.values.reduce(0) { $0 + $1.vertices }
        let totalFaces = meshAnchors.values.reduce(0) { $0 + $1.faces }
        return SpatialMeshStats(
            anchorCount: meshAnchors.count,
            vertexCount: totalVerts,
            faceCount: totalFaces,
            keyframeCount: keyframes.count,
            estimatedMemoryMB: Double(estimatedMemoryBytesLocked()) / (1024.0 * 1024.0),
            usesLiDAR: capabilities.supportsLiDARMesh
        )
    }

    /// Reprojects a keyframe onto the live camera pose using depth (LiDAR) or planar 2.5D depth (non-LiDAR)
    /// and reports valid pixel coverage so un-scanned occluded holes are detected.
    private func reprojectKeyframe(_ keyframe: SpatialKeyframe, toTransform liveTransform: simd_float4x4) -> (frame: PixelFrame, coverage: Double) {
        let w = keyframe.frame.width
        let h = keyframe.frame.height
        let rel = simd_mul(simd_inverse(keyframe.transform), liveTransform)
        let trans = SIMD3<Float>(rel.columns.3.x, rel.columns.3.y, rel.columns.3.z)
        let fx = max(keyframe.intrinsics.focalLengthX, Float(w) * 0.85)
        let fy = max(keyframe.intrinsics.focalLengthY, Float(h) * 0.85)

        // When translation & rotation are near zero, exact keyframe pixels require no resampling loss
        let rotTrace = rel.columns.0.x + rel.columns.1.y + rel.columns.2.z
        if simd_length(trans) < 0.015 && rotTrace > 2.995 {
            return (keyframe.frame, 1.0)
        }

        // Projective planar / depth-informed backward warp from keyframe into live pose
        let nominalDepth: Float = 2.0
        var outBytes = [UInt8](repeating: 0, count: w * h * 4)
        var validPixels = 0
        let invRel = simd_inverse(rel)

        for y in 0..<h {
            for x in 0..<w {
                let nx = (Float(x) - Float(w) * 0.5) / fx
                let ny = (Float(y) - Float(h) * 0.5) / fy
                var depth = nominalDepth
                if let dMap = keyframe.depthMap, keyframe.depthWidth > 0, keyframe.depthHeight > 0 {
                    let dx = min(keyframe.depthWidth - 1, max(0, (x * keyframe.depthWidth) / w))
                    let dy = min(keyframe.depthHeight - 1, max(0, (y * keyframe.depthHeight) / h))
                    let sampled = dMap[dy * keyframe.depthWidth + dx]
                    if sampled.isFinite && sampled > 0.2 && sampled < 12.0 {
                        depth = sampled
                    }
                }
                let pLive = SIMD4<Float>(nx * depth, -ny * depth, -depth, 1.0)
                let pKey = simd_mul(invRel, pLive)
                guard pKey.z < -0.1 else { continue }
                let kx = Int((pKey.x / -pKey.z) * fx + Float(w) * 0.5)
                let ky = Int((-pKey.y / -pKey.z) * fy + Float(h) * 0.5)
                guard kx >= 0, kx < w, ky >= 0, ky < h else { continue }

                let src = (ky * w + kx) * 4
                let dst = (y * w + x) * 4
                outBytes[dst] = keyframe.frame.bgraData[src]
                outBytes[dst + 1] = keyframe.frame.bgraData[src + 1]
                outBytes[dst + 2] = keyframe.frame.bgraData[src + 2]
                outBytes[dst + 3] = 255
                validPixels += 1
            }
        }
        let coverage = Double(validPixels) / Double(w * h)
        return (PixelFrame(width: w, height: h, bgraData: outBytes, timestamp: keyframe.timestamp), coverage)
    }

    private func estimatedMemoryBytesLocked() -> Int {
        keyframes.reduce(0) { sum, kf in
            sum + kf.frame.bgraData.count + (kf.depthMap?.count ?? 0) * MemoryLayout<Float>.size
        }
    }
}

extension SpatialBackgroundEngine: ARSessionDelegate {
    public func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let quality: SpatialTrackingQuality
        switch frame.camera.trackingState {
        case .normal:
            quality = .normal
        case .notAvailable:
            quality = .notAvailable
        case .limited(let reason):
            switch reason {
            case .excessiveMotion: quality = .limited("Di chuyển quá nhanh")
            case .insufficientFeatures: quality = .limited("Thiếu chi tiết môi trường")
            case .initializing: quality = .limited("Đang khởi tạo ARKit")
            case .relocalizing: quality = .limited("Đang định vị lại")
            @unknown default: quality = .limited("Giới hạn theo dõi")
            }
        }

        lock.lock()
        currentTransform = frame.camera.transform
        currentTracking = quality
        let orientation = activeOrientation
        arSequence &+= 1
        let seq = arSequence
        lock.unlock()

        onScanUpdated?(stats(), quality)

        if let callback = onCapturedFrame {
            let rawBuffer = frame.capturedImage
            let rawW = CVPixelBufferGetWidth(rawBuffer)
            let rawH = CVPixelBufferGetHeight(rawBuffer)
            let canonicalCI = normalizer.normalizeCIImage(
                CIImage(cvPixelBuffer: rawBuffer),
                target: orientation,
                position: .back,
                mirrored: false
            )
            let canonicalSize = normalizer.canonicalSize(rawWidth: rawW, rawHeight: rawH, target: orientation)
            var outBuffer: CVPixelBuffer?
            let attrs: [String: Any] = [
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                Int(canonicalSize.width),
                Int(canonicalSize.height),
                kCVPixelFormatType_32BGRA,
                attrs as CFDictionary,
                &outBuffer
            )
            if let outBuffer {
                ciContext.render(canonicalCI, to: outBuffer, bounds: CGRect(origin: .zero, size: canonicalSize), colorSpace: CGColorSpaceCreateDeviceRGB())
                let intrinsics = CameraIntrinsicsMatrix(matrix: frame.camera.intrinsics, referenceWidth: Int(canonicalSize.width), referenceHeight: Int(canonicalSize.height))
                let captured = CapturedCameraFrame(
                    sequence: seq,
                    generation: 9001,
                    timestamp: frame.timestamp,
                    pixelBuffer: outBuffer,
                    canonicalCIImage: canonicalCI,
                    canonicalWidth: Int(canonicalSize.width),
                    canonicalHeight: Int(canonicalSize.height),
                    deviceID: "arkit-back-world",
                    position: .back,
                    lensKind: .wide,
                    zoomFactor: 1.0,
                    orientation: orientation,
                    isMirrored: false,
                    intrinsics: intrinsics
                )
                var depthValues: [Float]?
                var dw = 0, dh = 0
                #if !targetEnvironment(simulator)
                if #available(iOS 14.0, *), let dMap = frame.sceneDepth?.depthMap {
                    dw = CVPixelBufferGetWidth(dMap)
                    dh = CVPixelBufferGetHeight(dMap)
                    if dw > 0, dh > 0, CVPixelBufferLockBaseAddress(dMap, .readOnly) == kCVReturnSuccess {
                        defer { CVPixelBufferUnlockBaseAddress(dMap, .readOnly) }
                        if let base = CVPixelBufferGetBaseAddress(dMap) {
                            let strideBytes = CVPixelBufferGetBytesPerRow(dMap)
                            var arr = [Float](repeating: 0, count: dw * dh)
                            for y in 0..<dh {
                                let row = base.advanced(by: y * strideBytes).assumingMemoryBound(to: Float32.self)
                                for x in 0..<dw { arr[y * dw + x] = row[x] }
                            }
                            depthValues = arr
                        }
                    }
                }
                #endif
                callback(captured, frame.camera.transform, depthValues, dw, dh, quality)
            }
        }
    }

    public func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        updateMeshStats(anchors)
    }

    public func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        updateMeshStats(anchors)
    }

    public func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
        lock.lock()
        for anchor in anchors {
            meshAnchors.removeValue(forKey: anchor.identifier)
        }
        lock.unlock()
    }

    private func updateMeshStats(_ anchors: [ARAnchor]) {
        #if !targetEnvironment(simulator)
        lock.lock()
        for anchor in anchors {
            if let mesh = anchor as? ARMeshAnchor {
                meshAnchors[mesh.identifier] = (mesh.geometry.vertices.count, mesh.geometry.faces.count)
            }
        }
        lock.unlock()
        #endif
    }
}
