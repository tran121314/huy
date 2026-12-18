import Foundation
import simd

/// Multi-direction rotational background scanner (Panorama Scan Mode).
/// Distinguishes nodal camera rotation from spatial 3D translation/parallax.
/// Never claims a single planar homography solves strong 3D parallax scenes.
public final class PanoramaBackgroundScanner: @unchecked Sendable {
    public struct SectorKey: Hashable, Sendable {
        public let yawBin: Int
        public let pitchBin: Int
    }

    public struct PanoramaTile: Sendable {
        public let yawDegrees: Double
        public let pitchDegrees: Double
        public let rollDegrees: Double
        public let frame: PixelFrame
        public let timestamp: TimeInterval
    }

    public struct PanoramaPreview: Sendable {
        public let sessionID: UUID
        public let capturedSectors: Set<SectorKey>
        public let targetSectors: Set<SectorKey>
        public let coverage: Double
        public let missingDirectionsHint: String
        public let parallaxWarning: String?
        public let previewAtlas: PixelFrame
        public let isReady: Bool
    }

    public enum IngestionResult: Equatable, Sendable {
        case accepted(coverage: Double)
        case rejectedPersonPresent
        case rejectedTranslationParallax(String)
        case rejectedOverlapMismatch(String)
    }

    public let sessionID: UUID
    public let yawBinDegrees: Double = 15.0
    public let pitchBinDegrees: Double = 15.0
    public let maxAllowedParallaxMeters: Double = 0.08
    public let maxAllowedResidualLuma: Double = 19.0

    private var tiles: [SectorKey: PanoramaTile] = [:]
    private var targetSectors: Set<SectorKey> = []
    private var referenceOriginTransform: simd_float4x4?
    private var referenceAttitude: simd_quatd?
    private var metadataTemplate: BackgroundMetadata?
    private var confirmedTiles: [SectorKey: PanoramaTile] = [:]
    public private(set) var confirmedMetadata: BackgroundMetadata?
    public private(set) var preview: PanoramaPreview
    public private(set) var isActivelyScanning: Bool = false
    public var hasConfirmedTiles: Bool { !confirmedTiles.isEmpty }

    public init(
        sessionID: UUID = UUID(),
        yawSpanBins: ClosedRange<Int> = -2...2,
        pitchSpanBins: ClosedRange<Int> = -1...1
    ) {
        self.sessionID = sessionID
        var targets: Set<SectorKey> = []
        for p in pitchSpanBins {
            for y in yawSpanBins {
                targets.insert(SectorKey(yawBin: y, pitchBin: p))
            }
        }
        self.targetSectors = targets
        self.preview = PanoramaPreview(
            sessionID: sessionID,
            capturedSectors: [],
            targetSectors: targets,
            coverage: 0,
            missingDirectionsHint: "Xoay điện thoại chậm tại chỗ khi phòng không có người.",
            parallaxWarning: nil,
            previewAtlas: PixelFrame.solid(width: 240, height: 120, b: 36, g: 30, r: 26),
            isReady: false
        )
    }

    public func beginScan(metadata: BackgroundMetadata, initialAttitude: simd_quatd?, initialTransform: simd_float4x4? = nil) {
        isActivelyScanning = true
        tiles.removeAll()
        metadataTemplate = metadata
        referenceAttitude = initialAttitude
        referenceOriginTransform = initialTransform
        publishPreview(parallaxWarning: nil)
    }

    @discardableResult
    public func ingestFrame(
        _ frame: PixelFrame,
        mask: [Float],
        trackedPerson: Bool,
        attitude: simd_quatd,
        arTransform: simd_float4x4? = nil,
        horizontalFOVDegrees: Double = 65.0
    ) -> IngestionResult {
        guard FixedBackgroundCapturer.isSceneEmpty(mask: mask, trackedPerson: trackedPerson, strict: true) else {
            publishPreview(parallaxWarning: "Phát hiện người trong khung hình — tạm dừng ghép toàn cảnh.")
            return .rejectedPersonPresent
        }

        if referenceAttitude == nil {
            referenceAttitude = attitude
        }
        if referenceOriginTransform == nil {
            referenceOriginTransform = arTransform
        }

        // Distinguish pure camera rotation from physical spatial translation (parallax check)
        if let tRef = referenceOriginTransform, let tCur = arTransform {
            let pRef = SIMD3<Float>(tRef.columns.3.x, tRef.columns.3.y, tRef.columns.3.z)
            let pCur = SIMD3<Float>(tCur.columns.3.x, tCur.columns.3.y, tCur.columns.3.z)
            let shiftMeters = Double(simd_distance(pRef, pCur))
            if shiftMeters > maxAllowedParallaxMeters {
                let msg = String(format: "Camera tịnh tiến %.2f m tạo parallax 3D. Hãy xoay tại chỗ hoặc chuyển sang Spatial Scan.", shiftMeters)
                publishPreview(parallaxWarning: msg)
                return .rejectedTranslationParallax(msg)
            }
        }

        let (yawDeg, pitchDeg, rollDeg) = relativeEulerDegrees(from: referenceAttitude!, to: attitude)
        let key = SectorKey(
            yawBin: Int((yawDeg / yawBinDegrees).rounded()),
            pitchBin: Int((pitchDeg / pitchBinDegrees).rounded())
        )

        // Check overlap agreement with adjacent captured tiles to catch unmodeled parallax/motion
        if let neighbor = nearestTile(toYaw: yawDeg, pitch: pitchDeg),
           abs(neighbor.yawDegrees - yawDeg) < horizontalFOVDegrees * 0.65,
           abs(neighbor.pitchDegrees - pitchDeg) < 35.0 {
            let overlapError = estimateRotationalOverlapError(
                tileA: neighbor,
                frameB: frame,
                yawB: yawDeg,
                pitchB: pitchDeg,
                fovDeg: horizontalFOVDegrees
            )
            if let overlapError, overlapError > maxAllowedResidualLuma {
                let msg = String(format: "Sai lệch vùng chồng lấp (%.1f) do dịch chuyển vị trí hoặc vật thể chuyển động.", overlapError)
                publishPreview(parallaxWarning: msg)
                return .rejectedOverlapMismatch(msg)
            }
        }

        tiles[key] = PanoramaTile(
            yawDegrees: yawDeg,
            pitchDegrees: pitchDeg,
            rollDegrees: rollDeg,
            frame: frame,
            timestamp: frame.timestamp
        )
        publishPreview(parallaxWarning: nil)
        return .accepted(coverage: preview.coverage)
    }

    /// Confirms the scanned panorama for use. Never activates unconfirmed scans.
    public func confirm() -> Bool {
        guard !tiles.isEmpty, let meta = metadataTemplate else { return false }
        isActivelyScanning = false
        confirmedTiles = tiles
        confirmedMetadata = BackgroundMetadata(
            cameraUniqueID: meta.cameraUniqueID,
            cameraPosition: meta.cameraPosition,
            lensKind: meta.lensKind,
            resolutionWidth: meta.resolutionWidth,
            resolutionHeight: meta.resolutionHeight,
            zoomFactor: meta.zoomFactor,
            orientation: meta.orientation,
            isMirrored: meta.isMirrored,
            intrinsics: meta.intrinsics,
            sessionID: sessionID,
            mode: .panorama,
            hasLiDAR: meta.hasLiDAR
        )
        return true
    }

    public func invalidate() {
        isActivelyScanning = false
        tiles.removeAll()
        confirmedTiles.removeAll()
        confirmedMetadata = nil
    }

    /// Projects the closest validated rotational view if current orientation falls within scanned coverage.
    /// Returns nil when looking outside scanned coverage (forces supplemental scan / Fail-Closed).
    public func renderView(for attitude: simd_quatd, maxAngularGapDegrees: Double = 18.0) -> PixelFrame? {
        guard let ref = referenceAttitude, !confirmedTiles.isEmpty else { return nil }
        let (yaw, pitch, _) = relativeEulerDegrees(from: ref, to: attitude)
        guard let best = nearestConfirmedTile(toYaw: yaw, pitch: pitch) else { return nil }
        let angularDist = hypot(best.yawDegrees - yaw, best.pitchDegrees - pitch)
        guard angularDist <= maxAngularGapDegrees else {
            return nil
        }
        return best.frame
    }

    public func missingTargetSectors() -> [SectorKey] {
        targetSectors.filter { !tiles.keys.contains($0) }.sorted { ($0.pitchBin, $0.yawBin) < ($1.pitchBin, $1.yawBin) }
    }

    private func relativeEulerDegrees(from ref: simd_quatd, to cur: simd_quatd) -> (yaw: Double, pitch: Double, roll: Double) {
        let delta = ref.normalized.conjugate * cur.normalized
        let q = delta.vector
        // Y-up / Z-forward aerospace-like extraction for phone yaw/pitch/roll
        let sinp = 2.0 * (q.w * q.x - q.y * q.z)
        let pitch = abs(sinp) >= 1.0 ? copysign(.pi / 2, sinp) : asin(sinp)
        let yaw = atan2(2.0 * (q.w * q.y + q.x * q.z), 1.0 - 2.0 * (q.x * q.x + q.y * q.y))
        let roll = atan2(2.0 * (q.w * q.z + q.x * q.y), 1.0 - 2.0 * (q.x * q.x + q.z * q.z))
        let rad2deg = 180.0 / .pi
        return (yaw * rad2deg, pitch * rad2deg, roll * rad2deg)
    }

    private func nearestTile(toYaw yaw: Double, pitch: Double) -> PanoramaTile? {
        tiles.values.min { hypot($0.yawDegrees - yaw, $0.pitchDegrees - pitch) < hypot($1.yawDegrees - yaw, $1.pitchDegrees - pitch) }
    }

    private func nearestConfirmedTile(toYaw yaw: Double, pitch: Double) -> PanoramaTile? {
        confirmedTiles.values.min { hypot($0.yawDegrees - yaw, $0.pitchDegrees - pitch) < hypot($1.yawDegrees - yaw, $1.pitchDegrees - pitch) }
    }

    private func estimateRotationalOverlapError(
        tileA: PanoramaTile,
        frameB: PixelFrame,
        yawB: Double,
        pitchB: Double,
        fovDeg: Double
    ) -> Double? {
        let dYaw = yawB - tileA.yawDegrees
        let dPitch = pitchB - tileA.pitchDegrees
        let shiftFracX = dYaw / max(fovDeg, 20.0)
        let shiftFracY = dPitch / max(fovDeg * Double(frameB.height) / Double(frameB.width), 20.0)
        guard abs(shiftFracX) < 0.75, abs(shiftFracY) < 0.75 else { return nil }

        let sampleW = 40
        let sampleH = 24
        var sumErr = 0.0
        var count = 0
        for sy in 0..<sampleH {
            for sx in 0..<sampleW {
                let nxB = (Double(sx) + 0.5) / Double(sampleW)
                let nyB = (Double(sy) + 0.5) / Double(sampleH)
                let nxA = nxB + shiftFracX
                let nyA = nyB + shiftFracY
                guard nxA >= 0.05, nxA <= 0.95, nyA >= 0.05, nyA <= 0.95 else { continue }
                let pxA = tileA.frame.pixel(x: Int(nxA * Double(tileA.frame.width - 1)), y: Int(nyA * Double(tileA.frame.height - 1)))
                let pxB = frameB.pixel(x: Int(nxB * Double(frameB.width - 1)), y: Int(nyB * Double(frameB.height - 1)))
                let lumaA = 0.114 * Double(pxA.b) + 0.587 * Double(pxA.g) + 0.299 * Double(pxA.r)
                let lumaB = 0.114 * Double(pxB.b) + 0.587 * Double(pxB.g) + 0.299 * Double(pxB.r)
                sumErr += abs(lumaA - lumaB)
                count += 1
            }
        }
        guard count >= 40 else { return nil }
        return sumErr / Double(count)
    }

    private func publishPreview(parallaxWarning: String?) {
        let coveredTargets = targetSectors.intersection(Set(tiles.keys)).count
        let coverage = targetSectors.isEmpty ? 0.0 : Double(coveredTargets) / Double(targetSectors.count)
        let missing = missingTargetSectors()
        let hint: String
        if missing.isEmpty {
            hint = "Đã quét đủ các hướng mục tiêu. Kiểm tra bản xem trước và xác nhận."
        } else {
            let needLeft = missing.contains { $0.yawBin < 0 }
            let needRight = missing.contains { $0.yawBin > 0 }
            let needUp = missing.contains { $0.pitchBin > 0 }
            let needDown = missing.contains { $0.pitchBin < 0 }
            var dirs: [String] = []
            if needLeft { dirs.append("trái") }
            if needRight { dirs.append("phải") }
            if needUp { dirs.append("lên") }
            if needDown { dirs.append("xuống") }
            hint = dirs.isEmpty ? "Tiếp tục quét vùng còn thiếu" : "Quét bổ sung hướng: \(dirs.joined(separator: ", "))"
        }

        let atlasW = 240
        let atlasH = 120
        var atlas = PixelFrame.solid(width: atlasW, height: atlasH, b: 36, g: 30, r: 26)
        // Paint captured sectors onto simplified equirectangular preview
        for (key, tile) in tiles {
            let cellW = atlasW / 5
            let cellH = atlasH / 3
            let cx = min(4, max(0, key.yawBin + 2))
            let cy = min(2, max(0, 1 - key.pitchBin))
            for py in 0..<cellH {
                let sy = (py * tile.frame.height) / cellH
                for px in 0..<cellW {
                    let sx = (px * tile.frame.width) / cellW
                    let c = tile.frame.pixel(x: sx, y: sy)
                    let dx = cx * cellW + px
                    let dy = cy * cellH + py
                    let idx = (dy * atlasW + dx) * 4
                    atlas.bgraData[idx] = c.b
                    atlas.bgraData[idx + 1] = c.g
                    atlas.bgraData[idx + 2] = c.r
                    atlas.bgraData[idx + 3] = 255
                }
            }
        }

        preview = PanoramaPreview(
            sessionID: sessionID,
            capturedSectors: Set(tiles.keys),
            targetSectors: targetSectors,
            coverage: coverage,
            missingDirectionsHint: hint,
            parallaxWarning: parallaxWarning,
            previewAtlas: atlas,
            isReady: !tiles.isEmpty && coverage >= 0.60 && parallaxWarning == nil
        )
    }
}
