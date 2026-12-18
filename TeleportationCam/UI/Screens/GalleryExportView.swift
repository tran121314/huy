import AVKit
import SwiftUI

public struct GalleryExportView: View {
    @EnvironmentObject private var coordinator: PipelineCoordinator
    @State private var selectedVideo: ExportedVideoItem?
    @State private var galleryMessage: String = ""

    public init() {}

    public var body: some View {
        NavigationStack {
            List {
                if !galleryMessage.isEmpty {
                    Section {
                        Text(galleryMessage)
                            .font(.caption)
                            .foregroundColor(AppTheme.accent)
                    }
                }

                if coordinator.exportedVideos.isEmpty {
                    Section {
                        VStack(spacing: 10) {
                            Image(systemName: "film")
                                .font(.largeTitle)
                                .foregroundColor(AppTheme.textSecondary)
                            Text("Chưa có video nào được xuất. Bấm Ghi MP4 ở màn hình Camera để tạo video.")
                                .font(.subheadline)
                                .foregroundColor(AppTheme.textSecondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    }
                } else {
                    ForEach(coordinator.exportedVideos) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.filename)
                                        .font(.subheadline.weight(.semibold))
                                    Text("\(item.formattedDuration) • \(item.formattedSize)")
                                        .font(.caption)
                                        .foregroundColor(AppTheme.textSecondary)
                                }
                                Spacer()
                                Button("Xem") {
                                    selectedVideo = item
                                }
                                .buttonStyle(.bordered)
                            }

                            HStack(spacing: 12) {
                                Button {
                                    Task {
                                        do {
                                            try await coordinator.videoExporter.saveToPhotos(item)
                                            await MainActor.run { galleryMessage = "Đã lưu \(item.filename) vào Ảnh." }
                                        } catch {
                                            await MainActor.run { galleryMessage = error.localizedDescription }
                                        }
                                    }
                                } label: {
                                    Label("Lưu Ảnh", systemImage: "square.and.arrow.down")
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(AppTheme.accent)

                                ShareLink(item: item.url) {
                                    Label("Chia sẻ", systemImage: "square.and.arrow.up")
                                }
                                .buttonStyle(.bordered)

                                Spacer()

                                Button(role: .destructive) {
                                    try? coordinator.videoExporter.deleteVideo(item)
                                    coordinator.refreshExports()
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.bordered)
                            }
                            .font(.caption)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.background.ignoresSafeArea())
            .navigationTitle("Video đã xuất")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        coordinator.refreshExports()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .sheet(item: $selectedVideo) { item in
                NavigationStack {
                    VideoPlayer(player: AVPlayer(url: item.url))
                        .ignoresSafeArea(edges: .bottom)
                        .navigationTitle(item.filename)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Đóng") { selectedVideo = nil }
                            }
                        }
                }
            }
        }
    }
}