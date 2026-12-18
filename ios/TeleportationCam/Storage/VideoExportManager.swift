import AVFoundation
import CoreVideo
import Foundation
import Photos
import UIKit

public struct ExportedVideoItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let url: URL
    public let filename: String
    public let createdAt: Date
    public let fileSizeBytes: Int64
    public let durationSeconds: Double

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    public var formattedDuration: String {
        String(format: "%.1f giây", durationSeconds)
    }
}

/// Real-time H.264 MP4 exporter using AVAssetWriter.
/// Receives ONLY post-PrivacyGuard composited frames (never raw camera frames when hidden/locked).
public final class VideoExportManager: @unchecked Sendable {
    public let exportsDirectory: URL

    private let writerQueue = DispatchQueue(label: "com.teleportationcam.videoexport", qos: .userInitiated)
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var recordingURL: URL?
    private var startTime: CMTime?
    private var lastPTS: CMTime = .zero
    private var frameSize: CGSize = .zero
    public private(set) var isRecording: Bool = false

    public init(exportsDirectory: URL? = nil) {
        if let exportsDirectory {
            self.exportsDirectory = exportsDirectory
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.exportsDirectory = docs.appendingPathComponent("Exports", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.exportsDirectory, withIntermediateDirectories: true)
    }

    public func startRecording(width: Int, height: Int) throws {
        var thrownError: Error?
        writerQueue.sync {
            if isRecording { return }
            do {
                try FileManager.default.createDirectory(at: exportsDirectory, withIntermediateDirectories: true)
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyyMMdd-HHmmss"
                let url = exportsDirectory.appendingPathComponent("TeleportationCam-\(formatter.string(from: Date())).mp4")
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }

                let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
                let evenW = max(2, width - (width % 2))
                let evenH = max(2, height - (height % 2))
                let videoSettings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: evenW,
                    AVVideoHeightKey: evenH,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: 6_000_000,
                        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                    ]
                ]
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
                input.expectsMediaDataInRealTime = true
                let attrs: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                    kCVPixelBufferWidthKey as String: evenW,
                    kCVPixelBufferHeightKey as String: evenH
                ]
                let bufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
                guard writer.canAdd(input) else {
                    throw NSError(domain: "TeleportationCam.VideoExport", code: -1, userInfo: [NSLocalizedDescriptionKey: "Không thể cấu hình AVAssetWriter."])
                }
                writer.add(input)
                writer.startWriting()

                self.assetWriter = writer
                self.videoInput = input
                self.adaptor = bufferAdaptor
                self.recordingURL = url
                self.frameSize = CGSize(width: evenW, height: evenH)
                self.startTime = nil
                self.lastPTS = .zero
                self.isRecording = true
            } catch {
                thrownError = error
            }
        }
        if let thrownError { throw thrownError }
    }

    public func appendCompositedFrame(_ frame: PixelFrame, timestampSeconds: TimeInterval) {
        writerQueue.async { [weak self] in
            guard let self, self.isRecording, let writer = self.assetWriter,
                  let input = self.videoInput, let adaptor = self.adaptor,
                  writer.status == .writing, input.isReadyForMoreMediaData else { return }

            let pts = CMTime(seconds: timestampSeconds, preferredTimescale: 600)
            if self.startTime == nil {
                writer.startSession(atSourceTime: pts)
                self.startTime = pts
                self.lastPTS = pts
            } else if pts <= self.lastPTS {
                return
            }
            self.lastPTS = pts

            guard let pool = adaptor.pixelBufferPool else { return }
            var pixelBuffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer) == kCVReturnSuccess,
                  let buffer = pixelBuffer else { return }

            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let dstStride = CVPixelBufferGetBytesPerRow(buffer)
                let copyW = min(frame.width, Int(self.frameSize.width))
                let copyH = min(frame.height, Int(self.frameSize.height))
                let srcStride = frame.width * 4
                frame.bgraData.withUnsafeBytes { rawPtr in
                    guard let srcBase = rawPtr.baseAddress else { return }
                    for y in 0..<copyH {
                        memcpy(base.advanced(by: y * dstStride), srcBase.advanced(by: y * srcStride), copyW * 4)
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: pts)
        }
    }

    public func stopRecording() async -> URL? {
        await withCheckedContinuation { continuation in
            writerQueue.async { [weak self] in
                guard let self, self.isRecording, let writer = self.assetWriter else {
                    continuation.resume(returning: nil)
                    return
                }
                self.isRecording = false
                self.videoInput?.markAsFinished()
                let url = self.recordingURL
                writer.finishWriting {
                    let successURL = (writer.status == .completed) ? url : nil
                    self.assetWriter = nil
                    self.videoInput = nil
                    self.adaptor = nil
                    self.recordingURL = nil
                    continuation.resume(returning: successURL)
                }
            }
        }
    }

    public func listExportedVideos() -> [ExportedVideoItem] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: exportsDirectory,
            includingPropertiesForKeys: [.creationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        return urls
            .filter { $0.pathExtension.lowercased() == "mp4" }
            .compactMap { url in
                let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
                let asset = AVURLAsset(url: url)
                let duration = CMTimeGetSeconds(asset.duration)
                return ExportedVideoItem(
                    id: url.lastPathComponent,
                    url: url,
                    filename: url.lastPathComponent,
                    createdAt: values?.creationDate ?? Date(),
                    fileSizeBytes: Int64(values?.fileSize ?? 0),
                    durationSeconds: duration.isFinite ? duration : 0
                )
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    public func deleteVideo(_ item: ExportedVideoItem) throws {
        if FileManager.default.fileExists(atPath: item.url.path) {
            try FileManager.default.removeItem(at: item.url)
        }
    }

    public func saveToPhotos(_ item: ExportedVideoItem) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw NSError(domain: "TeleportationCam.Photos", code: -1, userInfo: [NSLocalizedDescriptionKey: "Hãy cấp quyền Thêm vào Ảnh trong Cài đặt iPhone."])
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: item.url)
        }
    }
}