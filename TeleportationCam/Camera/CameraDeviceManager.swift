import AVFoundation
import Foundation

/// Immutable description of an available physical iPhone camera lens.
public struct CameraDeviceDescriptor: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let localizedName: String
    public let position: CameraPosition
    public let lensKind: CameraLensKind
    public let minZoomFactor: Double
    public let maxZoomFactor: Double

    public init(
        id: String,
        localizedName: String,
        position: CameraPosition,
        lensKind: CameraLensKind,
        minZoomFactor: Double = 1.0,
        maxZoomFactor: Double = 10.0
    ) {
        self.id = id
        self.localizedName = localizedName
        self.position = position
        self.lensKind = lensKind
        self.minZoomFactor = minZoomFactor
        self.maxZoomFactor = maxZoomFactor
    }
}

/// Discovers physical front & rear iPhone cameras (TrueDepth, Ultra Wide, Wide, Telephoto).
public final class CameraDeviceManager: @unchecked Sendable {
    public init() {}

    public func authorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .video)
    }

    public func requestAccess() async -> Bool {
        let current = authorizationStatus()
        if current == .authorized { return true }
        if current == .denied || current == .restricted { return false }
        return await AVCaptureDevice.requestAccess(for: .video)
    }

    public func discoverDevices() -> [CameraDeviceDescriptor] {
        var types: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera,
            .builtInUltraWideCamera,
            .builtInTelephotoCamera
        ]
        #if os(iOS)
        types.append(.builtInTrueDepthCamera)
        #endif
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: types,
            mediaType: .video,
            position: .unspecified
        )
        return session.devices.map { device in
            let position: CameraPosition = device.position == .front ? .front : .back
            let lens = mapLensKind(device.deviceType, position: position)
            return CameraDeviceDescriptor(
                id: device.uniqueID,
                localizedName: device.localizedName,
                position: position,
                lensKind: lens,
                minZoomFactor: Double(device.minAvailableVideoZoomFactor),
                maxZoomFactor: Double(min(device.maxAvailableVideoZoomFactor, 8.0))
            )
        }.sorted { lhs, rhs in
            if lhs.position != rhs.position {
                return lhs.position == .front
            }
            return lhs.lensKind.rawValue < rhs.lensKind.rawValue
        }
    }

    public func avCaptureDevice(for descriptor: CameraDeviceDescriptor) -> AVCaptureDevice? {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera, .builtInTrueDepthCamera],
            mediaType: .video,
            position: descriptor.position == .front ? .front : .back
        )
        return session.devices.first(where: { $0.uniqueID == descriptor.id })
    }

    private func mapLensKind(_ deviceType: AVCaptureDevice.DeviceType, position: CameraPosition) -> CameraLensKind {
        if position == .front && deviceType == .builtInTrueDepthCamera {
            return .trueDepth
        }
        switch deviceType {
        case .builtInUltraWideCamera:
            return .ultraWide
        case .builtInTelephotoCamera:
            return .telephoto
        case .builtInTrueDepthCamera:
            return .trueDepth
        default:
            return .wide
        }
    }
}
