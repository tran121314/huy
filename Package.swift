// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TeleportationCamCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "TeleportationCamCore",
            targets: ["TeleportationCamCore"]
        )
    ],
    targets: [
        .target(
            name: "TeleportationCamCore",
            path: "TeleportationCam",
            exclude: [
                "App",
                "UI",
                "Camera",
                "Vision",
                "Segmentation",
                "Storage",
                "Audio",
                "Performance",
                "Settings",
                "Resources",
                "Rendering/TeleportationShaders.metal",
                "Spatial/SpatialCapabilityChecker.swift",
                "Spatial/SpatialBackgroundEngine.swift"
            ],
            sources: [
                "Core",
                "CameraTracking",
                "Background",
                "Effects",
                "Privacy",
                "Gesture",
                "Rendering/FrameCompositor.swift"
            ]
        )
    ]
)