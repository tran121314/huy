import CoreGraphics
import Foundation
import UIKit

/// Port of `animecam/motion.py`:
/// Records 5.0s of empty room at 12 FPS (max 1280x720), JPEG 0.90 compressed, strict 32 MiB cap,
/// checks person absence on EVERY frame, replays with 0.5s smoothstep tail-to-head dissolve,
/// and invalidates automatically if camera moves beyond tolerance.
public enum DynamicBackgroundConstants {
    public static let duration: TimeInterval = 5.0
    public static let clearSeconds: TimeInterval = 0.8
    public static let sampleFPS: Double = 12.0
    public static let maxBytes: Int = 32 * 1024 * 1024
    public static let blendDuration: TimeInterval = 0.5
    public static let maxWidth: Int = 1280
    public static let maxHeight: Int = 720
}

public struct DynamicRoomClip: Sendable {
    public let width: Int
    public let height: Int
    public let metadata: BackgroundMetadata
    public let timestamps: [TimeInterval]
    public let jpegFrames: [Data]

    public var totalBytes: Int {
        jpegFrames.reduce(0) { $0 + $1.count }
    }

    public func position(at elapsed: TimeInterval) -> TimeInterval {
        let loopSpan = DynamicBackgroundConstants.duration - DynamicBackgroundConstants.blendDuration
        let mod = elapsed.truncatingRemainder(dividingBy: loopSpan)
        let positive = mod >= 0 ? mod : mod + loopSpan
        return DynamicBackgroundConstants.blendDuration + positive
    }

    public func sampleIndices(at elapsed: TimeInterval) -> (first: Int, second: Int?, weight: Double) {
        let t = position(at: elapsed)
        let first = max(0, bisectRight(timestamps, t) - 1)
        let overlap = t - (DynamicBackgroundConstants.duration - DynamicBackgroundConstants.blendDuration)
        if overlap < 0 {
            return (first, nil, 0.0)
        }
        let second = max(0, bisectRight(timestamps, overlap) - 1)
        let fraction = min(1.0, max(0.0, overlap / DynamicBackgroundConstants.blendDuration))
        let smoothWeight = fraction * fraction * (3.0 - 2.0 * fraction)
        return (first, second, smoothWeight)
    }

    private func bisectRight(_ array: [TimeInterval], _ value: TimeInterval) -> Int {
        var low = 0
        var high = array.count
        while low < high {
            let mid = (low + high) / 2
            if value < array[mid] {
                high = mid
            } else {
                low = mid + 1
            }
        }
        return low
    }
}

public final class DynamicLoopPlayer: @unchecked Sendable {
    public let clip: DynamicRoomClip
    private var cache: [Int: PixelFrame] = [:]
    private var cacheOrder: [Int] = []
    private let lock = NSLock()

    public init(clip: DynamicRoomClip) {
        self.clip = clip
    }

    public func decodeFrame(at index: Int) -> PixelFrame? {
        lock.lock()
        if let cached = cache[index] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard index >= 0, index < clip.jpegFrames.count else { return nil }
        guard let image = UIImage(data: clip.jpegFrames[index]), let cgImage = image.cgImage else { return nil }
        let w = cgImage.width
        let h = cgImage.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: &bytes,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        let decoded = PixelFrame(width: w, height: h, bgraData: bytes, timestamp: clip.timestamps[index])

        lock.lock()
        if cacheOrder.count >= 2, let evicted = cacheOrder.first {
            cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
        cache[index] = decoded
        cacheOrder.append(index)
        lock.unlock()
        return decoded
    }

    public func render(elapsed: TimeInterval) -> PixelFrame? {
        let (firstIdx, secondIdx, weight) = clip.sampleIndices(at: elapsed)
        guard let firstFrame = decodeFrame(at: firstIdx) else { return nil }
        guard let secondIdx, let secondFrame = decodeFrame(at: secondIdx),
              firstFrame.width == secondFrame.width, firstFrame.height == secondFrame.height else {
            return firstFrame
        }
        let w1 = Float(1.0 - weight)
        let w2 = Float(weight)
        var blended = [UInt8](repeating: 0, count: firstFrame.bgraData.count)
        for i in 0..<blended.count {
            let v = Float(firstFrame.bgraData[i]) * w1 + Float(secondFrame.bgraData[i]) * w2
            blended[i] = UInt8(min(max(v, 0), 255))
        }
        return PixelFrame(width: firstFrame.width, height: firstFrame.height, bgraData: blended, timestamp: elapsed)
    }
}

public struct DynamicRecordingProgress: Sendable {
    public let sessionID: UUID
    public let message: String
    public let percent: Int
    public let clip: DynamicRoomClip?
    public let failed: Bool
}

public final class DynamicRoomRecorder: @unchecked Sendable {
    public let sessionID: UUID
    public let width: Int
    public let height: Int
    public let encodeWidth: Int
    public let encodeHeight: Int
    public let maxMemoryBytes: Int

    private var clearSince: TimeInterval?
    private var recordStart: TimeInterval?
    private var lastFrameTime: TimeInterval?
    private var anchorGray128x72: [UInt8]?
    private var timestamps: [TimeInterval] = []
    private var frames: [Data] = []
    private var totalBytes: Int = 0

    public private(set) var progress: DynamicRecordingProgress
    public var isRecording: Bool { progress.clip == nil && !progress.failed }

    public init(
        sessionID: UUID = UUID(),
        width: Int,
        height: Int,
        maxMemoryBytes: Int = DynamicBackgroundConstants.maxBytes
    ) {
        self.sessionID = sessionID
        self.width = width
        self.height = height
        self.maxMemoryBytes = maxMemoryBytes
        let scale = min(
            1.0,
            Double(DynamicBackgroundConstants.maxWidth) / Double(width),
            Double(DynamicBackgroundConstants.maxHeight) / Double(height)
        )
        self.encodeWidth = max(1, Int((Double(width) * scale).rounded()))
        self.encodeHeight = max(1, Int((Double(height) * scale).rounded()))
        self.progress = DynamicRecordingProgress(
            sessionID: sessionID,
            message: "Rời khung hình và giữ iPhone cố định.",
            percent: 0,
            clip: nil,
            failed: false
        )
    }

    public func update(
        frame: PixelFrame,
        mask: [Float],
        trackedPerson: Bool,
        metadata: BackgroundMetadata,
        now: TimeInterval,
        jpegEncoder: ((PixelFrame) -> Data?)? = nil
    ) {
        guard isRecording else { return }

        if !FixedBackgroundCapturer.isSceneEmpty(mask: mask, trackedPerson: trackedPerson, strict: true) {
            reset(message: "Có người trong hình. Đang chờ phòng trống…")
            return
        }
        if let last = lastFrameTime, !(now > last && now - last <= 0.4) {
            reset(message: "Camera bị gián đoạn. Đang chờ ghi lại…")
            return
        }
        lastFrameTime = now

        let gray = downsample128x72Gray(frame: frame)
        let meanLuma = gray.reduce(0.0) { $0 + Double($1) } / Double(gray.count)
        if meanLuma <= 8.0 || meanLuma >= 247.0 {
            reset(message: "Hình quá sáng hoặc quá tối.")
            return
        }

        if clearSince == nil {
            clearSince = now
            anchorGray128x72 = gray
        }

        if let anchor = anchorGray128x72 {
            var largeChanges = 0
            for i in 0..<gray.count where abs(Int(gray[i]) - Int(anchor[i])) > 32 {
                largeChanges += 1
            }
            if Double(largeChanges) / Double(gray.count) > 0.25 {
                reset(message: "Cảnh thay đổi nhiều hoặc camera dịch chuyển. Giữ yên iPhone.")
                return
            }
        }

        guard let clearStart = clearSince else { return }
        if now - clearStart < DynamicBackgroundConstants.clearSeconds {
            progress = DynamicRecordingProgress(sessionID: sessionID, message: "Phòng trống. Chuẩn bị ghi…", percent: 0, clip: nil, failed: false)
            return
        }

        if recordStart == nil { recordStart = now }
        let elapsed = now - (recordStart ?? now)
        if elapsed >= DynamicBackgroundConstants.duration {
            if frames.count < 20 {
                reset(message: "Camera quá chậm. Hãy ghi lại.", failed: true)
                return
            }
            let loopMeta = BackgroundMetadata(
                cameraUniqueID: metadata.cameraUniqueID,
                cameraPosition: metadata.cameraPosition,
                lensKind: metadata.lensKind,
                resolutionWidth: width,
                resolutionHeight: height,
                zoomFactor: metadata.zoomFactor,
                orientation: metadata.orientation,
                isMirrored: metadata.isMirrored,
                intrinsics: metadata.intrinsics,
                sessionID: sessionID,
                mode: .dynamicLoop,
                hasLiDAR: metadata.hasLiDAR
            )
            let clip = DynamicRoomClip(width: width, height: height, metadata: loopMeta, timestamps: timestamps, jpegFrames: frames)
            progress = DynamicRecordingProgress(sessionID: sessionID, message: "Xem lại trước khi dùng.", percent: 100, clip: clip, failed: false)
            timestamps.removeAll()
            frames.removeAll()
            return
        }

        if let prevTime = timestamps.last,
           Int(elapsed * DynamicBackgroundConstants.sampleFPS) == Int(prevTime * DynamicBackgroundConstants.sampleFPS) {
            return
        }

        let targetFrame = (encodeWidth == frame.width && encodeHeight == frame.height)
            ? frame
            : resizeFrame(frame, toWidth: encodeWidth, height: encodeHeight)

        let encoded = jpegEncoder?(targetFrame) ?? encodeJPEG(frame: targetFrame, quality: 0.90)
        guard let data = encoded, totalBytes + data.count <= maxMemoryBytes else {
            reset(message: "Không tạo được nền động trong giới hạn bộ nhớ 32 MiB.", failed: true)
            return
        }
        totalBytes += data.count
        timestamps.append(elapsed)
        frames.append(data)

        let msg = String(format: "Đang ghi · %.1f / 5 giây", elapsed).replacingOccurrences(of: ".", with: ",")
        let pct = min(99, Int(100.0 * elapsed / DynamicBackgroundConstants.duration))
        progress = DynamicRecordingProgress(sessionID: sessionID, message: msg, percent: pct, clip: nil, failed: false)
    }

    private func reset(message: String, failed: Bool = false) {
        progress = DynamicRecordingProgress(sessionID: sessionID, message: message, percent: 0, clip: nil, failed: failed)
        clearSince = nil
        recordStart = nil
        lastFrameTime = nil
        anchorGray128x72 = nil
        timestamps.removeAll()
        frames.removeAll()
        totalBytes = 0
    }

    private func downsample128x72Gray(frame: PixelFrame) -> [UInt8] {
        let w = 128, h = 72
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let sy = min(frame.height - 1, (y * frame.height) / h)
            for x in 0..<w {
                let sx = min(frame.width - 1, (x * frame.width) / w)
                let p = frame.pixel(x: sx, y: sy)
                let luma = 0.114 * Double(p.b) + 0.587 * Double(p.g) + 0.299 * Double(p.r)
                out[y * w + x] = UInt8(min(max(luma, 0), 255))
            }
        }
        return out
    }

    private func resizeFrame(_ frame: PixelFrame, toWidth outW: Int, height outH: Int) -> PixelFrame {
        var bytes = [UInt8](repeating: 255, count: outW * outH * 4)
        for y in 0..<outH {
            let sy = min(frame.height - 1, (y * frame.height) / outH)
            for x in 0..<outW {
                let sx = min(frame.width - 1, (x * frame.width) / outW)
                let src = (sy * frame.width + sx) * 4
                let dst = (y * outW + x) * 4
                bytes[dst] = frame.bgraData[src]
                bytes[dst + 1] = frame.bgraData[src + 1]
                bytes[dst + 2] = frame.bgraData[src + 2]
            }
        }
        return PixelFrame(width: outW, height: outH, bgraData: bytes, timestamp: frame.timestamp)
    }

    private func encodeJPEG(frame: PixelFrame, quality: CGFloat) -> Data? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        var copy = frame.bgraData
        guard let ctx = CGContext(
            data: &copy,
            width: frame.width,
            height: frame.height,
            bitsPerComponent: 8,
            bytesPerRow: frame.width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ), let cgImage = ctx.makeImage() else { return nil }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: quality)
    }
}
