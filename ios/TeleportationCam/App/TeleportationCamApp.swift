import SwiftUI

@main
struct TeleportationCamApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var coordinator: PipelineCoordinator
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let appSettings = AppSettings()
        _settings = StateObject(wrappedValue: appSettings)
        _coordinator = StateObject(wrappedValue: PipelineCoordinator(settings: appSettings))
    }

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(settings)
                .environmentObject(coordinator)
                .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                if coordinator.isRecordingVideo {
                    coordinator.toggleVideoRecording()
                }
            }
        }
    }
}