#if os(iOS)
import CoreMotion
#endif
import Foundation
import simd

/// Configurable thresholds for detecting camera rotation, tilt, translation, zoom, and lens/camera switches.
public struct MovementThresholds: Equatable, Sendable {
    public var maxRotationDegrees: Double
    public var maxTranslationMeters: Double
    public var maxVisualShiftPixels160: Double
    public var maxScaleDivergence: Double
    public var maxParallaxSpreadPixels: Double
    public var maxAccelerationG: Double
    public var maxZoomDelta: Double
    public var hysteresisFrames: Int

    public init(
        maxRotationDegrees: Double = 3.5,
        maxTranslationMeters: Double = 0.04,
        maxVisualShiftPixels160: Double = 4.5,
        maxScaleDivergence: Double = 0.04,
        maxParallaxSpreadPixels: Double = 3.5,
        maxAccelerationG: Double = 0.28,
        maxZoomDelta: Double = 0.03,
        hysteresisFrames: Int = 5
    ) {
        self.maxRotationDegrees = maxRotationDegrees
        self.maxTranslationMeters = maxTranslationMeters
        self.maxVisualShiftPixels160 = maxVisualShiftPixels160
        self.maxScaleDivergence = maxScaleDivergence
        self.maxParallaxSpreadPixels = maxParallaxSpreadPixels
        self.maxAccelerationG = maxAccelerationG
        self.maxZoomDelta = maxZoomDelta
        self.hysteresisFrames = hysteresisFrames
    }
}

/// Snapshot of sensor + visual motion cues used both live and in unit-test simulations.
public struct MovementSample: Sendable {
    public var attitudeQuaternion: simd_quatd?
    public var userAccelerationG: SIMD3<Double>
    public var arTransform: simd_float4x4?
    public var luma160x90: [Float]?
    public var safeMask160x90: [Bool]?
    public var deviceID: String
    public var position: CameraPosition
    public var lensKind: CameraLensKind
    public var zoomFactor: Double
    public var orientation: CanonicalOrientation

    public init(
        attitudeQuaternion: simd_quatd? = nil,
        userAccelerationG: SIMD3<Double> = .zero,
        arTransform: simd_float4x4? = nil,
        luma160x90: [Float]? = nil,
        safeMask160x90: [Bool]? = nil,
        deviceID: String = "default",
        position: CameraPosition = .front,
        lensKind: CameraLensKind = .wide,
        zoomFactor: Double = 1.0,
        orientation: CanonicalOrientation = .portrait
    ) {
        self.attitudeQuaternion = attitudeQuaternion
        self.userAccelerationG = userAccelerationG
        self.arTransform = arTransform
        self.luma160x90 = luma160x90
        self.safeMask160x90 = safeMask160x90
        self.deviceID = deviceID
        self.position = position
        self.lensKind = lensKind
        self.zoomFactor = zoomFactor
        self.orientation = orientation
    }
}

public enum CameraMovementStatus: Equatable, Sendable {
    case stable
    case warning(String)
    case stale(String)

    public var isStale: Bool {
        if case .stale = self { return true }
        return false
    }
}

/// Visual + IMU + 6DoF movement detector.
/// Crucially does NOT rely solely on gyro rotation: uses block-flow translation & radial divergence
/// on unmasked background regions to catch lateral/vertical shifts and forward/backward translation.
public final class CameraMovementDetector: @unchecked Sendable {
    public var thresholds: MovementThresholds

    private let lock = NSLock()
#if os(iOS)
    private let motionManager = CMMotionManager()
#endif
    private var referenceAttitude: simd_quatd?
    private var referenceTransform: simd_float4x4?
    private var referenceLuma: [Float]?
    private var referenceMetadata: BackgroundMetadata?
    private var exceedCount: Int = 0
    private var latestQuaternion: simd_quatd?
    private var latestAcceleration: SIMD3<Double> = .zero

    public private(set) var status: CameraMovementStatus = .stable

    public init(thresholds: MovementThresholds = MovementThresholds()) {
        self.thresholds = thresholds
    }

    public func startSensors() {
        #if os(iOS)
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
        motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: OperationQueue()) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let q = motion.attitude.quaternion
            let quat = simd_quatd(ix: q.x, iy: q.y, iz: q.z, r: q.w)
            let acc = SIMD3<Double>(motion.userAcceleration.x, motion.userAcceleration.y, motion.userAcceleration.z)
            self.lock.lock()
            self.latestQuaternion = quat
            self.latestAcceleration = acc
            self.lock.unlock()
        }
        #endif
    }

    public func stopSensors() {
        #if os(iOS)
        motionManager.stopDeviceMotionUpdates()
        #endif
    }

    public func currentSensorState() -> (quaternion: simd_quatd?, acceleration: SIMD3<Double>) {
        lock.lock()
        defer { lock.unlock() }
        return (latestQuaternion, latestAcceleration)
    }

    public func anchor(
        metadata: BackgroundMetadata,
        luma160x90: [Float]? = nil,
        attitudeQuaternion: simd_quatd? = nil,
        arTransform: simd_float4x4? = nil
    ) {
        lock.lock()
        referenceMetadata = metadata
        referenceLuma = luma160x90
        referenceAttitude = attitudeQuaternion ?? latestQuaternion
        referenceTransform = arTransform
        exceedCount = 0
        status = .stable
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        referenceMetadata = nil
        referenceLuma = nil
        referenceAttitude = nil
        referenceTransform = nil
        exceedCount = 0
        status = .stable
        lock.unlock()
    }

    /// Evaluates current frame/sensor sample against the anchored Fixed/Dynamic background.
    @discardableResult
    public func evaluate(sample: MovementSample) -> CameraMovementStatus {
        lock.lock()
        defer { lock.unlock() }

        guard let refMeta = referenceMetadata else {
            status = .stable
            return status
        }

        // 1. Immediate discrete hardware / geometry invalidation (no hysteresis)
        if sample.position != refMeta.cameraPosition {
            status = .stale("Đã đổi camera (\(refMeta.cameraPosition.displayName) -> \(sample.position.displayName)).")
            return status
        }
        if !refMeta.cameraUniqueID.isEmpty && !sample.deviceID.isEmpty && sample.deviceID != refMeta.cameraUniqueID {
            status = .stale("Thiết bị camera đã thay đổi.")
            return status
        }
        if sample.lensKind != refMeta.lensKind {
            status = .stale("Đã chuyển ống kính (\(refMeta.lensKind.displayName) -> \(sample.lensKind.displayName)).")
            return status
        }
        if sample.orientation != refMeta.orientation {
            status = .stale("Đã xoay hướng màn hình (\(refMeta.orientation.displayName) -> \(sample.orientation.displayName)).")
            return status
        }
        if abs(sample.zoomFactor - refMeta.zoomFactor) > thresholds.maxZoomDelta {
            status = .stale(String(format: "Mức zoom thay đổi (%.2fx -> %.2fx).", refMeta.zoomFactor, sample.zoomFactor))
            return status
        }

        // 2. Continuous rotation, 6DoF translation, IMU impulse, and visual translation/scale flow
        var violationReason: String?

        if let qRef = referenceAttitude, let qCur = sample.attitudeQuaternion {
            let dot = min(1.0, abs(simd_dot(qRef.normalized.vector, qCur.normalized.vector)))
            let angleDeg = 2.0 * acos(dot) * 180.0 / .pi
            if angleDeg > thresholds.maxRotationDegrees {
                violationReason = String(format: "Camera bị xoay/nghiêng %.1f°.", angleDeg)
            }
        }

        if violationReason == nil, let tRef = referenceTransform, let tCur = sample.arTransform {
            let pRef = SIMD3<Float>(tRef.columns.3.x, tRef.columns.3.y, tRef.columns.3.z)
            let pCur = SIMD3<Float>(tCur.columns.3.x, tCur.columns.3.y, tCur.columns.3.z)
            let meters = Double(simd_distance(pRef, pCur))
            if meters > thresholds.maxTranslationMeters {
                violationReason = String(format: "Camera dịch chuyển %.2f m trong không gian.", meters)
            }
        }

        if violationReason == nil, let refLuma = referenceLuma, let curLuma = sample.luma160x90,
           refLuma.count == 160 * 90, curLuma.count == 160 * 90 {
            let flow = estimateBackgroundFlow(reference: refLuma, current: curLuma, safeMask: sample.safeMask160x90)
            if let flow {
                if flow.translationMagnitude > thresholds.maxVisualShiftPixels160 {
                    violationReason = String(format: "Phát hiện tịnh tiến khung cảnh (%.1f px).", flow.translationMagnitude)
                } else if flow.scaleDivergence > thresholds.maxScaleDivergence {
                    violationReason = "Camera tiến gần hoặc lùi xa."
                } else if flow.parallaxSpread > thresholds.maxParallaxSpreadPixels {
                    violationReason = "Góc nhìn thay đổi tạo parallax nền."
                }
            }
        }

        if violationReason == nil {
            let accelMag = Double(simd_length(sample.userAccelerationG))
            if accelMag > thresholds.maxAccelerationG {
                violationReason = "Camera rung lắc mạnh."
            }
        }

        if let reason = violationReason {
            exceedCount = min(thresholds.hysteresisFrames + 4, exceedCount + 1)
            if exceedCount >= thresholds.hysteresisFrames {
                status = .stale(reason)
            } else {
                status = .warning(reason)
            }
        } else {
            exceedCount = max(0, exceedCount - 1)
            if exceedCount == 0 {
                status = .stable
            }
        }
        return status
    }

    private struct VisualFlowEstimate {
        let translationMagnitude: Double
        let scaleDivergence: Double
        let parallaxSpread: Double
    }

    /// Block-matching optical shift across 4x3 patches on unmasked background pixels (160x90).
    /// Captures pure lateral/vertical shifts and forward/backward zoom-like divergence
    /// even when gyroscope reports zero rotation.
    private func estimateBackgroundFlow(
        reference: [Float],
        current: [Float],
        safeMask: [Bool]?
    ) -> VisualFlowEstimate? {
        let w = 160
        let h = 90
        let searchRadius = 6
        let patchW = 24
        let patchH = 18
        var vectors: [(center: SIMD2<Double>, shift: SIMD2<Double>)] = []

        let refMean = reference.reduce(0, +) / Float(reference.count)
        let curMean = current.reduce(0, +) / Float(current.count)
        let lumaBias = curMean - refMean

        for gy in 0..<3 {
            for gx in 0..<4 {
                let x0 = 14 + gx * 34
                let y0 = 12 + gy * 24
                var safeCount = 0
                var refEnergy: Double = 0
                for py in 0..<patchH {
                    for px in 0..<patchW {
                        let idx = (y0 + py) * w + (x0 + px)
                        if safeMask?[idx] ?? true {
                            safeCount += 1
                            if px + 1 < patchW {
                                refEnergy += Double(abs(reference[idx] - reference[idx + 1]))
                            }
                        }
                    }
                }
                if safeCount < (patchW * patchH) / 2 { continue }
                if refEnergy / Double(safeCount) < 2.2 { continue } // flat textureless patch

                var bestDx = 0
                var bestDy = 0
                var bestSAD = Double.greatestFiniteMagnitude
                var zeroSAD = 0.0

                for dy in -searchRadius...searchRadius {
                    for dx in -searchRadius...searchRadius {
                        var sad = 0.0
                        var samples = 0
                        for py in stride(from: 0, to: patchH, by: 2) {
                            for px in stride(from: 0, to: patchW, by: 2) {
                                let rx = x0 + px
                                let ry = y0 + py
                                let cx = rx + dx
                                let cy = ry + dy
                                guard cx >= 0, cx < w, cy >= 0, cy < h else { continue }
                                let rIdx = ry * w + rx
                                if !(safeMask?[rIdx] ?? true) { continue }
                                let cIdx = cy * w + cx
                                sad += Double(abs((current[cIdx] - lumaBias) - reference[rIdx]))
                                samples += 1
                            }
                        }
                        guard samples > 16 else { continue }
                        let meanSAD = sad / Double(samples)
                        if dx == 0 && dy == 0 { zeroSAD = meanSAD }
                        if meanSAD < bestSAD {
                            bestSAD = meanSAD
                            bestDx = dx
                            bestDy = dy
                        }
                    }
                }
                if bestSAD + 0.5 < zeroSAD || (bestDx == 0 && bestDy == 0) {
                    let center = SIMD2<Double>(Double(x0 + patchW / 2 - w / 2), Double(y0 + patchH / 2 - h / 2))
                    vectors.append((center, SIMD2<Double>(Double(bestDx), Double(bestDy))))
                }
            }
        }

        guard vectors.count >= 4 else { return nil }
        let sortedX = vectors.map { $0.shift.x }.sorted()
        let sortedY = vectors.map { $0.shift.y }.sorted()
        let medianShift = SIMD2<Double>(sortedX[sortedX.count / 2], sortedY[sortedY.count / 2])
        let translationMag = simd_length(medianShift)

        // Radial divergence (forward/backward camera motion) and residual parallax spread
        var radialTerms: [Double] = []
        var spreadSum = 0.0
        for item in vectors {
            let residual = item.shift - medianShift
            spreadSum += simd_length(residual)
            let rLen = simd_length(item.center)
            if rLen > 12.0 {
                radialTerms.append(simd_dot(residual, item.center / rLen) / rLen)
            }
        }
        let scaleDiv = radialTerms.isEmpty ? 0.0 : abs(radialTerms.reduce(0, +) / Double(radialTerms.count))
        let spread = spreadSum / Double(vectors.count)
        return VisualFlowEstimate(translationMagnitude: translationMag, scaleDivergence: scaleDiv, parallaxSpread: spread)
    }
}
