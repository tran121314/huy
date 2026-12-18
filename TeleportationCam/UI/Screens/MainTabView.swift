import SwiftUI

public struct MainTabView: View {
    @EnvironmentObject private var coordinator: PipelineCoordinator
    @State private var selectedTab: Int = 0

    public init() {}

    public var body: some View {
        TabView(selection: $selectedTab) {
            HomeCameraView()
                .tabItem {
                    Label("Camera", systemImage: "camera.aperture")
                }
                .tag(0)

            BackgroundManagerView()
                .tabItem {
                    Label("Ảnh nền", systemImage: "photo.stack")
                }
                .tag(1)

            GalleryExportView()
                .tabItem {
                    Label("Thư viện", systemImage: "film.stack")
                }
                .tag(2)

            SettingsView()
                .tabItem {
                    Label("Cài đặt", systemImage: "slider.horizontal.3")
                }
                .tag(3)
        }
        .tint(AppTheme.accent)
        .background(AppTheme.background.ignoresSafeArea())
    }
}