import ARKit
import Foundation

/// Runtime hardware capability report for ARKit 6DoF tracking, LiDAR mesh, and depth.
/// Never assumes every iPhone has LiDAR or that the front camera supports world tracking.
public struct SpatialCapabilities: Equatable, Sendable {
    public let supportsWorldTracking: Bool
    public let supportsLiDARMesh: Bool
    public let supportsSceneDepth: Bool
    public let frontSupportsWorldMesh: Bool

    public init(
        supportsWorldTracking: Bool,
        supportsLiDARMesh: Bool,
        supportsSceneDepth: Bool,
        frontSupportsWorldMesh: Bool = false
    ) {
        self.supportsWorldTracking = supportsWorldTracking
        self.supportsLiDARMesh = supportsLiDARMesh
        self.supportsSceneDepth = supportsSceneDepth
        self.frontSupportsWorldMesh = frontSupportsWorldMesh
    }

    public var reconstructionDescription: String {
        if supportsLiDARMesh {
            return "LiDAR 3D Mesh + Scene Depth (6DoF)"
        } else if supportsWorldTracking {
            return "2.5D Keyframe + 6DoF Pose (Không có LiDAR)"
        } else {
            return "Không hỗ trợ ARKit World Tracking"
        }
    }
}

public enum SpatialCapabilityChecker {
    public static func current(for position: CameraPosition) -> SpatialCapabilities {
        if position == .front {
            return SpatialCapabilities(
                supportsWorldTracking: false,
                supportsLiDARMesh: false,
                supportsSceneDepth: false,
                frontSupportsWorldMesh: false
            )
        }
        #if targetEnvironment(simulator)
        return SpatialCapabilities(
            supportsWorldTracking: false,
            supportsLiDARMesh: false,
            supportsSceneDepth: false,
            frontSupportsWorldMesh: false
        )
        #else
        let worldSupported = ARWorldTrackingConfiguration.isSupported
        let lidarMesh = worldSupported && ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
        let sceneDepth = worldSupported && ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
        return SpatialCapabilities(
            supportsWorldTracking: worldSupported,
            supportsLiDARMesh: lidarMesh,
            supportsSceneDepth: sceneDepth,
            frontSupportsWorldMesh: false
        )
        #endif
    }
}
