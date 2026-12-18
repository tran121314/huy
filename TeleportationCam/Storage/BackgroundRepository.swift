import CryptoKit
import Foundation
import UIKit

/// Atomic PNG + BackgroundMetadata persistence keyed by physical camera identity + orientation.
/// Preserves desktop `animecam/background_file.py` limits (16 MP max, 64 MiB max, atomic write).
public final class BackgroundRepository: @unchecked Sendable {
    public enum StorageError: LocalizedError {
        case invalidPNG
        case dimensionsExceedLimit
        case fileTooLarge
        case mismatchedSize(expected: CGSize, actual: CGSize)
        case encodingFailed

        public var errorDescription: String? {
            switch self {
            case .invalidPNG: return "Hãy chọn tệp ảnh PNG hợp lệ."
            case .dimensionsExceedLimit: return "Kích thước ảnh PNG vượt giới hạn 16 Megapixel."
            case .fileTooLarge: return "Tệp PNG lớn hơn 64 MiB."
            case .mismatchedSize(let exp, let act):
                return "Nền đã lưu \(Int(act.width)) × \(Int(act.height)) không khớp camera \(Int(exp.width)) × \(Int(exp.height))."
            case .encodingFailed: return "Không thể mã hóa hoặc ghi tệp ảnh nền."
            }
        }
    }

    public static let pngHeader: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52]
    public static let maxPixels = 16 * 1024 * 1024
    public static let maxFileBytes = 64 * 1024 * 1024

    public let rootDirectory: URL

    public init(rootDirectory: URL? = nil) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootDirectory = appSupport.appendingPathComponent("TeleportationCam/Backgrounds", isDirectory: true)
        }
    }

    public func storageKey(
        cameraUniqueID: String,
        position: CameraPosition,
        lensKind: CameraLensKind,
        orientation: CanonicalOrientation
    ) -> String {
        let raw = "\(cameraUniqueID)|\(position.rawValue)|\(lensKind.rawValue)|\(orientation.rawValue)"
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public func rememberedPaths(for metadata: BackgroundMetadata) -> (imageURL: URL, metaURL: URL) {
        let key = storageKey(
            cameraUniqueID: metadata.cameraUniqueID,
            position: metadata.cameraPosition,
            lensKind: metadata.lensKind,
            orientation: metadata.orientation
        )
        return (
            rootDirectory.appendingPathComponent("\(key).png"),
            rootDirectory.appendingPathComponent("\(key).json")
        )
    }

    public func rememberedPaths(cameraUniqueID: String, position: CameraPosition, lens: CameraLensKind, orientation: CanonicalOrientation) -> (imageURL: URL, metaURL: URL) {
        let key = storageKey(cameraUniqueID: cameraUniqueID, position: position, lensKind: lens, orientation: orientation)
        return (
            rootDirectory.appendingPathComponent("\(key).png"),
            rootDirectory.appendingPathComponent("\(key).json")
        )
    }

    public func hasRememberedBackground(cameraUniqueID: String, position: CameraPosition, lens: CameraLensKind, orientation: CanonicalOrientation) -> Bool {
        let paths = rememberedPaths(cameraUniqueID: cameraUniqueID, position: position, lens: lens, orientation: orientation)
        return FileManager.default.fileExists(atPath: paths.imageURL.path) && FileManager.default.fileExists(atPath: paths.metaURL.path)
    }

    public func saveRemembered(image: PixelFrame, metadata: BackgroundMetadata) throws {
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let paths = rememberedPaths(for: metadata)
        try writePNG(image: image, to: paths.imageURL)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let metaData = try encoder.encode(metadata)
        try writeAtomic(data: metaData, to: paths.metaURL)
    }

    public func loadRemembered(
        cameraUniqueID: String,
        position: CameraPosition,
        lens: CameraLensKind,
        orientation: CanonicalOrientation,
        expectedSize: CGSize? = nil
    ) throws -> (image: PixelFrame, metadata: BackgroundMetadata)? {
        let paths = rememberedPaths(cameraUniqueID: cameraUniqueID, position: position, lens: lens, orientation: orientation)
        guard FileManager.default.fileExists(atPath: paths.imageURL.path),
              FileManager.default.fileExists(atPath: paths.metaURL.path) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let metaData = try Data(contentsOf: paths.metaURL)
        let metadata = try decoder.decode(BackgroundMetadata.self, from: metaData)
        let image = try readPNG(from: paths.imageURL, expectedSize: expectedSize)
        return (image, metadata)
    }

    public func forgetRemembered(cameraUniqueID: String, position: CameraPosition, lens: CameraLensKind, orientation: CanonicalOrientation) throws {
        let paths = rememberedPaths(cameraUniqueID: cameraUniqueID, position: position, lens: lens, orientation: orientation)
        if FileManager.default.fileExists(atPath: paths.imageURL.path) {
            try FileManager.default.removeItem(at: paths.imageURL)
        }
        if FileManager.default.fileExists(atPath: paths.metaURL.path) {
            try FileManager.default.removeItem(at: paths.metaURL)
        }
    }

    public func writePNG(image: PixelFrame, to destination: URL) throws {
        let pixels = image.width * image.height
        guard pixels > 0, pixels <= Self.maxPixels else {
            throw StorageError.dimensionsExceedLimit
        }
        guard let cgImage = makeCGImage(from: image),
              let pngData = UIImage(cgImage: cgImage).pngData() else {
            throw StorageError.encodingFailed
        }
        guard pngData.count <= Self.maxFileBytes else {
            throw StorageError.fileTooLarge
        }
        try writeAtomic(data: pngData, to: destination)
    }

    public func readPNG(from url: URL, expectedSize: CGSize? = nil) throws -> PixelFrame {
        let data = try Data(contentsOf: url)
        guard data.count >= 24, data.count <= Self.maxFileBytes else {
            throw data.count > Self.maxFileBytes ? StorageError.fileTooLarge : StorageError.invalidPNG
        }
        let headerBytes = [UInt8](data.prefix(16))
        guard headerBytes == Self.pngHeader else {
            throw StorageError.invalidPNG
        }
        let width = Int(UInt32(bigEndian: data[16..<20].withUnsafeBytes { $0.load(as: UInt32.self) }))
        let height = Int(UInt32(bigEndian: data[20..<24].withUnsafeBytes { $0.load(as: UInt32.self) }))
        guard width > 0, height > 0, width * height <= Self.maxPixels else {
            throw StorageError.dimensionsExceedLimit
        }
        if let expected = expectedSize, (width != Int(expected.width) || height != Int(expected.height)) {
            throw StorageError.mismatchedSize(expected: expected, actual: CGSize(width: width, height: height))
        }
        guard let uiImage = UIImage(data: data), let cgImage = uiImage.cgImage,
              cgImage.width == width, cgImage.height == height else {
            throw StorageError.invalidPNG
        }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw StorageError.invalidPNG
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return PixelFrame(width: width, height: height, bgraData: bytes)
    }

    public func makeCGImage(from frame: PixelFrame) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let data = Data(frame.bgraData)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: frame.width,
            height: frame.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: frame.width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    private func writeAtomic(data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let temp = dir.appendingPathComponent(".tmp-\(UUID().uuidString)")
        try data.write(to: temp, options: .atomic)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: url)
        }
    }
}