import Foundation

/// Preserves exact desktop `animecam/background.py` image-processing algorithms:
/// - Person detection veto (`_auto_empty`, manual threshold)
/// - Illumination-invariant `_same_scene` (10/90 percentile gain + median offset + residual check)
/// - 2.0s auto stability / 3.0s manual countdown + 12-frame mean synthesis
/// - Unmasked-region drift hysteresis (`check_drift`)
/// - Pending preview confirmation before replacing an active background.
public final class FixedBackgroundCapturer: @unchecked Sendable {
    public struct PendingCandidate: Sendable {
        public let image: PixelFrame
        public let metadata: BackgroundMetadata
        public let luma160x90: [Float]
    }

    public private(set) var confirmedImage: PixelFrame?
    public private(set) var confirmedMetadata: BackgroundMetadata?
    public private(set) var pendingCandidate: PendingCandidate?
    public private(set) var status: String = "Chưa có ảnh nền"
    public private(set) var warning: String = ""
    public private(set) var autoArmed: Bool = true

    private var dueTime: TimeInterval?
    private var captureKind: String? // "auto" or "manual"
    private var sumBuffer: [Float]?
    private var frameCount: Int = 0
    private var emptySince: TimeInterval?
    private var autoPrevious: [Float]?
    private var autoAnchor: [Float]?
    private var autoLastTime: TimeInterval?
    private var driftCount: Int = 0

    public var isPendingCapture: Bool { dueTime != nil }

    public init() {}

    public func armAuto() {
        autoArmed = true
        dueTime = nil
        sumBuffer = nil
        frameCount = 0
        captureKind = nil
        resetEmpty()
        status = "Rời khung hình, giữ camera cố định."
    }

    public func pauseCapture() {
        dueTime = nil
        sumBuffer = nil
        frameCount = 0
        captureKind = nil
        resetEmpty()
        status = confirmedImage != nil ? "Đã có ảnh nền" : "Chưa có ảnh nền"
    }

    public func requestManualCapture(now: TimeInterval, delay: TimeInterval = 3.0) {
        dueTime = now + delay
        sumBuffer = nil
        frameCount = 0
        captureKind = "manual"
        resetEmpty()
        status = "Rời khung hình — sẽ chụp sau \(Int(delay)) giây"
    }

    public func discardPendingCandidate() {
        pendingCandidate = nil
        status = confirmedImage != nil ? "Đã giữ nền hiện tại" : "Chưa có ảnh nền"
    }

    @discardableResult
    public func confirmPendingCandidate() -> PendingCandidate? {
        guard let candidate = pendingCandidate else { return nil }
        confirmedImage = candidate.image
        confirmedMetadata = candidate.metadata
        pendingCandidate = nil
        autoArmed = false
        dueTime = nil
        sumBuffer = nil
        frameCount = 0
        captureKind = nil
        resetEmpty()
        warning = ""
        driftCount = 0
        status = "Đã xác nhận ảnh nền"
        return candidate
    }

    public func applyConfirmed(image: PixelFrame, metadata: BackgroundMetadata, statusMessage: String = "Đang dùng ảnh nền") {
        confirmedImage = image
        confirmedMetadata = metadata
        pendingCandidate = nil
        autoArmed = false
        dueTime = nil
        sumBuffer = nil
        frameCount = 0
        captureKind = nil
        resetEmpty()
        warning = ""
        driftCount = 0
        status = statusMessage
    }

    public func invalidate() {
        confirmedImage = nil
        confirmedMetadata = nil
        pendingCandidate = nil
        warning = ""
        driftCount = 0
        status = "Chưa có ảnh nền"
    }

    // MARK: - Core Desktop Algorithms

    public static func isSceneEmpty(mask: [Float], trackedPerson: Bool, strict: Bool = true) -> Bool {
        if trackedPerson || mask.isEmpty { return false }
        for v in mask where !v.isFinite { return false }
        if strict {
            var over12 = 0
            var over65 = 0
            for v in mask {
                if v > 0.12 { over12 += 1 }
                if v > 0.65 { over65 += 1 }
            }
            let total = Double(mask.count)
            return (Double(over12) / total) < 0.004 && (Double(over65) / total) < 0.0005
        } else {
            var over40 = 0
            for v in mask where v > 0.40 { over40 += 1 }
            return (Double(over40) / Double(mask.count)) <= 0.025
        }
    }

    public static func isSameScene(current: [Float], reference: [Float]) -> Bool {
        guard current.count == reference.count, !current.isEmpty else { return false }
        let refSorted = reference.sorted()
        let curSorted = current.sorted()
        let lowIdx = Int(Double(reference.count - 1) * 0.10)
        let highIdx = Int(Double(reference.count - 1) * 0.90)
        let refLow = refSorted[lowIdx]
        let refHigh = refSorted[highIdx]
        let curLow = curSorted[lowIdx]
        let curHigh = curSorted[highIdx]

        let gain: Float = (refHigh - refLow) > 15.0 ? (curHigh - curLow) / (refHigh - refLow) : 1.0
        if gain < 0.80 || gain > 1.25 { return false }

        var differences = [Float](repeating: 0, count: current.count)
        for i in 0..<current.count {
            differences[i] = current[i] - reference[i] * gain
        }
        let sortedDiff = differences.sorted()
        let offset = sortedDiff[sortedDiff.count / 2]
        if abs(offset) > 24.0 { return false }

        var residualSum: Double = 0
        var outlierCount = 0
        for d in differences {
            let r = abs(d - offset)
            residualSum += Double(r)
            if r > 10.0 { outlierCount += 1 }
        }
        let meanResidual = residualSum / Double(differences.count)
        let outlierRatio = Double(outlierCount) / Double(differences.count)
        return meanResidual < 2.5 && outlierRatio < 0.02
    }

    public static func downsampleLuma160x90(frame: PixelFrame) -> [Float] {
        let outW = 160
        let outH = 90
        var luma = [Float](repeating: 0, count: outW * outH)
        for y in 0..<outH {
            let sy = min(frame.height - 1, (y * frame.height) / outH)
            for x in 0..<outW {
                let sx = min(frame.width - 1, (x * frame.width) / outW)
                let idx = (sy * frame.width + sx) * 4
                let b = Float(frame.bgraData[idx])
                let g = Float(frame.bgraData[idx + 1])
                let r = Float(frame.bgraData[idx + 2])
                luma[y * outW + x] = 0.114 * b + 0.587 * g + 0.299 * r
            }
        }
        return luma
    }

    public func updateAuto(
        frame: PixelFrame,
        mask: [Float],
        now: TimeInterval,
        trackedPerson: Bool,
        enabled: Bool,
        fresh: Bool
    ) {
        if !enabled {
            resetEmpty()
            if captureKind == "auto" {
                dueTime = nil; sumBuffer = nil; frameCount = 0; captureKind = nil
                status = "Đã dừng tự chụp nền"
            } else if autoArmed && confirmedImage == nil && captureKind != "manual" {
                status = "Tự chụp đã tắt. Bấm Chụp nền trống để chụp."
            }
            return
        }
        guard autoArmed, captureKind != "manual" else { return }

        if !fresh || !Self.isSceneEmpty(mask: mask, trackedPerson: trackedPerson, strict: true) {
            resetEmpty()
            if captureKind == "auto" {
                dueTime = nil; sumBuffer = nil; frameCount = 0; captureKind = nil
            }
            status = "Chờ mọi người rời khung hình…"
            return
        }

        let gray = Self.downsampleLuma160x90(frame: frame)
        let meanBrightness = gray.reduce(0, +) / Float(gray.count)
        if meanBrightness < 8.0 || meanBrightness > 247.0 {
            resetEmpty()
            dueTime = nil; sumBuffer = nil; frameCount = 0; captureKind = nil
            status = "Hình quá tối hoặc quá sáng."
            return
        }

        var stable = false
        if let prev = autoPrevious, let last = autoLastTime, now > last, (now - last) <= 0.35 {
            stable = Self.isSameScene(current: gray, reference: prev)
            if stable, let anchor = autoAnchor {
                stable = Self.isSameScene(current: gray, reference: anchor)
            }
        }
        autoPrevious = gray
        autoLastTime = now

        if !stable {
            emptySince = nil
            autoAnchor = gray
            if captureKind == "auto" {
                dueTime = nil; sumBuffer = nil; frameCount = 0; captureKind = nil
            }
            status = "Giữ camera cố định…"
            return
        }

        if captureKind == "auto" { return }
        if emptySince == nil { emptySince = now }
        let elapsed = now - (emptySince ?? now)
        if elapsed < 2.0 {
            status = String(format: "Nền ổn định: %.1f/2,0 giây", elapsed)
            return
        }
        dueTime = now
        sumBuffer = nil
        frameCount = 0
        captureKind = "auto"
        status = "Đang tự chụp nền trống…"
    }

    /// Accumulates 12 clean frames; produces a `PendingCandidate` preview for confirmation.
    /// Does NOT overwrite `confirmedImage` automatically if `requireUserConfirmation` is true.
    @discardableResult
    public func updateCapture(
        frame: PixelFrame,
        mask: [Float],
        now: TimeInterval,
        trackedPerson: Bool,
        metadata: BackgroundMetadata,
        requireUserConfirmation: Bool = true
    ) -> PendingCandidate? {
        guard let due = dueTime else { return nil }
        if now < due {
            status = String(format: "Rời khung hình — còn %.1f giây", due - now)
            return nil
        }

        let invalid: Bool
        if captureKind == "auto" {
            invalid = !Self.isSceneEmpty(mask: mask, trackedPerson: trackedPerson, strict: true)
        } else {
            invalid = !Self.isSceneEmpty(mask: mask, trackedPerson: trackedPerson, strict: false)
        }
        if invalid {
            dueTime = nil; sumBuffer = nil; frameCount = 0; captureKind = nil
            resetEmpty()
            status = "Chụp không thành công: vẫn còn người."
            return nil
        }

        if sumBuffer == nil || sumBuffer?.count != frame.bgraData.count {
            sumBuffer = [Float](repeating: 0, count: frame.bgraData.count)
        }
        for i in 0..<frame.bgraData.count {
            sumBuffer![i] += Float(frame.bgraData[i])
        }
        frameCount += 1
        status = "Đang chụp nền trống… \(frameCount)/12"
        if frameCount < 12 { return nil }

        let divisor = Float(frameCount)
        var averaged = [UInt8](repeating: 0, count: frame.bgraData.count)
        for i in 0..<averaged.count {
            let val = min(max(sumBuffer![i] / divisor, 0), 255)
            averaged[i] = UInt8(val)
        }
        let resultFrame = PixelFrame(width: frame.width, height: frame.height, bgraData: averaged, timestamp: now)
        let candidate = PendingCandidate(
            image: resultFrame,
            metadata: metadata,
            luma160x90: Self.downsampleLuma160x90(frame: resultFrame)
        )
        dueTime = nil; sumBuffer = nil; frameCount = 0; captureKind = nil
        resetEmpty()

        if requireUserConfirmation {
            pendingCandidate = candidate
            autoArmed = false
            status = "Đã chụp nền — hãy xem trước và xác nhận"
        } else {
            confirmedImage = candidate.image
            confirmedMetadata = candidate.metadata
            autoArmed = false
            warning = ""
            driftCount = 0
            status = "Đã chụp nền trống"
        }
        return candidate
    }

    @discardableResult
    public func checkDrift(frame: PixelFrame, mask160x90: [Float]) -> String {
        guard let bg = confirmedImage else { return "" }
        let liveLuma = Self.downsampleLuma160x90(frame: frame)
        let bgLuma = Self.downsampleLuma160x90(frame: bg)
        let w = 160
        let h = 90
        guard mask160x90.count == w * h else { return warning }

        // 9x9 safety dilation around mask > 0.08
        var safe = [Bool](repeating: true, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                if mask160x90[y * w + x] > 0.08 {
                    for dy in -4...4 {
                        let ny = y + dy
                        if ny < 0 || ny >= h { continue }
                        for dx in -4...4 {
                            let nx = x + dx
                            if nx >= 0 && nx < w {
                                safe[ny * w + nx] = false
                            }
                        }
                    }
                }
            }
        }
        let safeCount = safe.reduce(0) { $0 + ($1 ? 1 : 0) }
        if Double(safeCount) < Double(w * h) * 0.12 {
            return warning
        }

        var differences = [Float]()
        differences.reserveCapacity(safeCount)
        for i in 0..<(w * h) where safe[i] {
            differences.append(liveLuma[i] - bgLuma[i])
        }
        let sorted = differences.sorted()
        let median = sorted[sorted.count / 2]
        let illumination = abs(median)
        let structure = differences.reduce(0.0) { $0 + Double(abs($1 - median)) } / Double(differences.count)
        let drift = illumination > 22.0 || structure > 16.0
        driftCount = drift ? min(12, driftCount + 1) : max(0, driftCount - 1)
        if driftCount >= 6 {
            warning = "Camera, căn phòng hoặc ánh sáng đã thay đổi — hãy chụp lại nền"
        } else if driftCount == 0 {
            warning = ""
        }
        return warning
    }

    private func resetEmpty() {
        emptySince = nil
        autoPrevious = nil
        autoAnchor = nil
        autoLastTime = nil
    }
}
