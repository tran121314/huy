import SwiftUI
import UniformTypeIdentifiers

public struct BackgroundManagerView: View {
    @EnvironmentObject private var coordinator: PipelineCoordinator
    @State private var importingPNG = false
    @State private var scrubProgress: Double = 0
    @State private var scrubPaused: Bool = false

    public init() {}

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    healthAndPreviewCard
                    metadataCard
                    fixedAndDynamicCard
                    inPlaceAndPanoramaCard
                    spatialCard
                    rememberedStorageCard
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .background(AppTheme.background.ignoresSafeArea())
            .navigationTitle("Quản lý ảnh nền")
            .fileImporter(isPresented: $importingPNG, allowedContentTypes: [.png]) { result in
                if case .success(let url) = result {
                    coordinator.importBackgroundPNG(from: url)
                }
            }
        }
    }

    private var healthAndPreviewCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Xem trước ảnh nền")
                    .font(.headline)
                Spacer()
                StatusPill(
                    text: coordinator.backgroundHealth.label,
                    color: coordinator.backgroundHealth.isUsableForPrivacy ? AppTheme.success : AppTheme.warning
                )
            }

            if let pending = coordinator.pendingCandidatePreview {
                VStack(spacing: 8) {
                    Image(decorative: pending, scale: 1.0, orientation: .up)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 220)
                        .cornerRadius(12)
                    Text("Bản chụp mới đang chờ xác nhận")
                        .font(.caption)
                        .foregroundColor(AppTheme.accent)
                    HStack(spacing: 10) {
                        Button("Chụp lại") {
                            coordinator.discardPendingBackground()
                            coordinator.startFixedBackgroundCapture()
                        }
                        .buttonStyle(.bordered)
                        Button("Hủy") {
                            coordinator.discardPendingBackground()
                        }
                        .buttonStyle(.bordered)
                        Button("Xác nhận dùng nền này") {
                            coordinator.confirmPendingBackground()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.accent)
                    }
                }
            } else if let confirmed = coordinator.confirmedBackgroundPreview {
                Image(decorative: confirmed, scale: 1.0, orientation: .up)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 220)
                    .cornerRadius(12)
                HStack(spacing: 10) {
                    Button("Chụp lại") {
                        coordinator.startFixedBackgroundCapture()
                    }
                    .buttonStyle(.bordered)
                    .disabled(!coordinator.isCameraRunning)

                    Button("Xóa nền", role: .destructive) {
                        coordinator.deleteActiveBackground()
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                Text("Chưa có ảnh nền được xác nhận.")
                    .font(.subheadline)
                    .foregroundColor(AppTheme.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 100)
                    .background(Color.black.opacity(0.4))
                    .cornerRadius(12)
            }
        }
        .padding(14)
        .background(AppTheme.surface)
        .cornerRadius(14)
    }

    @ViewBuilder
    private var metadataCard: some View {
        if let meta = coordinator.confirmedMetadata {
            VStack(alignment: .leading, spacing: 6) {
                Text("Metadata nền đang dùng")
                    .font(.subheadline.weight(.semibold))
                Text("\(meta.cameraPosition.displayName) • \(meta.lensKind.displayName) • \(meta.resolutionWidth)x\(meta.resolutionHeight)")
                    .font(.caption)
                    .foregroundColor(AppTheme.textSecondary)
                Text(String(format: "Zoom %.2fx • Hướng %@ • Gương %@ • LiDAR %@", meta.zoomFactor, meta.orientation.displayName, meta.isMirrored ? "Bật" : "Tắt", meta.hasLiDAR ? "Có" : "Không"))
                    .font(.caption)
                    .foregroundColor(AppTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(AppTheme.surface)
            .cornerRadius(12)
        }
    }

    private var fixedAndDynamicCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Nền cố định & Nền động 5 giây")
                .font(.headline)

            HStack(spacing: 10) {
                Button("Chụp nền trống") {
                    coordinator.startFixedBackgroundCapture()
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.accent)
                .disabled(!coordinator.isCameraRunning)

                Button("Tự chụp (2s)") {
                    coordinator.armAutoCapture()
                }
                .buttonStyle(.bordered)
                .disabled(!coordinator.isCameraRunning)

                Button("Nhập PNG") {
                    importingPNG = true
                }
                .buttonStyle(.bordered)
            }

            Divider().overlay(AppTheme.border)

            if let dyn = coordinator.dynamicProgress {
                Text(dyn.message)
                    .font(.caption)
                    .foregroundColor(AppTheme.accent)
                ProgressView(value: Double(dyn.percent), total: 100.0)
                    .tint(AppTheme.accent)
                if let clip = dyn.clip {
                    HStack {
                        Button(scrubPaused ? "Phát" : "Tạm dừng") {
                            scrubPaused.toggle()
                        }
                        .buttonStyle(.bordered)
                        Slider(value: $scrubProgress, in: 0...Double(max(1, clip.jpegFrames.count - 1)), step: 1)
                    }
                    HStack {
                        Button("Ghi lại") {
                            coordinator.startDynamicRecording()
                        }
                        .buttonStyle(.bordered)
                        Button("Hủy") {
                            coordinator.cancelActiveScan()
                        }
                        .buttonStyle(.bordered)
                        Button("Xác nhận nền động") {
                            coordinator.confirmDynamicRecording()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.accent)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Button("Khóa ẩn & Ghi 5s") {
                        coordinator.startDynamicRecording()
                    }
                    .buttonStyle(.bordered)
                    .disabled(!coordinator.isCameraRunning)

                    if coordinator.backgroundEngine.dynamicPlayer != nil {
                        Button("Chuyển về nền tĩnh") {
                            coordinator.stopDynamicToStill()
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(AppTheme.surface)
        .cornerRadius(14)
    }

    private var inPlaceAndPanoramaCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quét tại chỗ & Panorama đa hướng")
                .font(.headline)

            if let scan = coordinator.inPlacePreview, let img = coordinator.inPlacePreviewImage {
                Image(decorative: img, scale: 1.0, orientation: .up)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 180)
                    .cornerRadius(10)
                Text("\(scan.hint) (\(Int(scan.coverage * 100))%)")
                    .font(.caption)
                    .foregroundColor(AppTheme.accent)
                HStack {
                    if scan.canFill {
                        Button("Vá vùng thiếu") { coordinator.fillInPlaceGaps() }
                            .buttonStyle(.bordered)
                    }
                    Button("Hủy") { coordinator.cancelActiveScan() }
                        .buttonStyle(.bordered)
                    Button("Dùng nền này") { coordinator.confirmInPlaceScan() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!scan.ready)
                }
            } else if let pano = coordinator.panoramaPreview, let img = coordinator.panoramaPreviewImage {
                Image(decorative: img, scale: 1.0, orientation: .up)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 150)
                    .cornerRadius(10)
                Text("\(pano.missingDirectionsHint) (\(Int(pano.coverage * 100))%)")
                    .font(.caption)
                if let warn = pano.parallaxWarning {
                    Text(warn)
                        .font(.caption)
                        .foregroundColor(AppTheme.warning)
                }
                HStack {
                    Button("Hủy") { coordinator.cancelActiveScan() }
                        .buttonStyle(.bordered)
                    Button("Xác nhận Panorama") { coordinator.confirmPanoramaScan() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!pano.isReady)
                }
            } else {
                HStack(spacing: 10) {
                    Button("Quét tại chỗ") { coordinator.startInPlaceScan() }
                        .buttonStyle(.bordered)
                        .disabled(!coordinator.isCameraRunning)
                    Button("Quét Panorama") { coordinator.startPanoramaScan() }
                        .buttonStyle(.bordered)
                        .disabled(!coordinator.isCameraRunning)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(AppTheme.surface)
        .cornerRadius(14)
    }

    private var spatialCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Spatial Scan (ARKit 6DoF)")
                .font(.headline)
            Text(coordinator.spatialCapabilities.reconstructionDescription)
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
            Text("Keyframes: \(coordinator.spatialStats.keyframeCount) • Mesh anchors: \(coordinator.spatialStats.anchorCount) • RAM: \(String(format: "%.1f", coordinator.spatialStats.estimatedMemoryMB)) MB")
                .font(.caption2.monospacedDigit())
                .foregroundColor(AppTheme.textSecondary)
            HStack(spacing: 10) {
                Button("Bắt đầu Spatial Scan") { coordinator.startSpatialScan() }
                    .buttonStyle(.bordered)
                    .disabled(coordinator.selectedDevice?.position != .back)
                Button("Xác nhận Spatial") { coordinator.confirmSpatialScan() }
                    .buttonStyle(.borderedProminent)
                    .disabled(coordinator.spatialStats.keyframeCount == 0)
                Button("Về Camera thường") { coordinator.stopSpatialAndResumeStandardCamera() }
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(AppTheme.surface)
        .cornerRadius(14)
    }

    private var rememberedStorageCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nhớ nền theo từng camera")
                .font(.headline)
            HStack(spacing: 10) {
                Button("Nhớ nền hiện tại") {
                    coordinator.rememberCurrentBackground()
                }
                .buttonStyle(.bordered)
                .disabled(coordinator.confirmedMetadata == nil)

                Button("Quên nền đã nhớ", role: .destructive) {
                    coordinator.forgetRememberedBackground()
                }
                .buttonStyle(.bordered)
                .disabled(!coordinator.hasRememberedForCurrentCamera)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(AppTheme.surface)
        .cornerRadius(14)
    }
}