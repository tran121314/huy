import SwiftUI

public struct HomeCameraView: View {
    @EnvironmentObject private var coordinator: PipelineCoordinator
    @EnvironmentObject private var settings: AppSettings

    public init() {}

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    topStatusBar
                    LivePreviewView(
                        image: coordinator.previewImage,
                        emptyText: coordinator.isCameraRunning ? "Đang chờ khung hình…" : "Bật camera để xem trước",
                        gestureProgress: coordinator.gestureProgress,
                        isPrivacyLocked: coordinator.isPrivacyLocked
                    )
                    .frame(minHeight: 280, maxHeight: 380)

                    if !coordinator.warningBanner.isEmpty || coordinator.backgroundHealth.isStale {
                        warningCallout
                    }

                    cameraAndModeControls
                    primaryActionGrid
                    telemetryFooter
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .background(AppTheme.background.ignoresSafeArea())
            .navigationTitle("Teleportation Cam")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var topStatusBar: some View {
        HStack(spacing: 8) {
            StatusPill(
                text: coordinator.isPrivacyLocked ? "Đã khóa ẩn" : coordinator.teleportState.displayName,
                color: coordinator.isPrivacyLocked ? AppTheme.warning : (coordinator.teleportState == .hidden ? AppTheme.accent : AppTheme.success)
            )
            StatusPill(
                text: coordinator.backgroundHealth.label,
                color: coordinator.backgroundHealth.isUsableForPrivacy ? AppTheme.success : AppTheme.warning
            )
            Spacer()
            Text("\(Int(coordinator.metrics.fps.rounded())) FPS")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    private var warningCallout: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(AppTheme.warning)
            Text(coordinator.backgroundHealth.isStale ? coordinator.backgroundHealth.label : coordinator.warningBanner)
                .font(.caption)
                .foregroundColor(AppTheme.textPrimary)
            Spacer()
            if coordinator.backgroundHealth.isStale {
                Button("Chụp lại") {
                    coordinator.startFixedBackgroundCapture()
                }
                .font(.caption.weight(.bold))
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.warning)
            }
        }
        .padding(10)
        .background(AppTheme.warning.opacity(0.14))
        .cornerRadius(12)
    }

    private var cameraAndModeControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Menu {
                    ForEach(coordinator.availableDevices) { device in
                        Button("\(device.position.displayName) • \(device.lensKind.displayName)") {
                            coordinator.selectCamera(device)
                        }
                    }
                } label: {
                    HStack {
                        Image(systemName: "camera.fill")
                        Text(coordinator.selectedDevice.map { "\($0.position.displayName) (\($0.lensKind.displayName))" } ?? "Chọn camera")
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.down")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(AppTheme.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(AppTheme.surface)
                    .cornerRadius(10)
                }

                Button {
                    coordinator.switchCameraPosition()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(AppTheme.textPrimary)
                        .padding(10)
                        .background(AppTheme.surface)
                        .cornerRadius(10)
                }
                .accessibilityLabel("Đổi camera trước sau")
            }

            HStack(spacing: 10) {
                Picker("Chế độ nền", selection: Binding(
                    get: { coordinator.captureMode },
                    set: { coordinator.setCaptureMode($0) }
                )) {
                    ForEach(BackgroundCaptureMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .tint(AppTheme.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(AppTheme.surface)
                .cornerRadius(10)

                Spacer()

                HStack(spacing: 6) {
                    ForEach([1.0, 2.0], id: \.self) { z in
                        Button("\(Int(z))x") {
                            coordinator.setZoom(z)
                        }
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(abs(coordinator.currentZoom - z) < 0.1 ? AppTheme.accent : AppTheme.surface)
                        .foregroundColor(abs(coordinator.currentZoom - z) < 0.1 ? .black : AppTheme.textPrimary)
                        .cornerRadius(8)
                    }
                }
            }
        }
    }

    private var primaryActionGrid: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    if coordinator.isCameraRunning {
                        coordinator.stopCamera()
                    } else {
                        coordinator.startCamera()
                    }
                } label: {
                    Label(coordinator.isCameraRunning ? "Dừng camera" : "Bật camera", systemImage: coordinator.isCameraRunning ? "stop.circle.fill" : "play.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(coordinator.isCameraRunning ? AppTheme.danger : AppTheme.accent)
                        .foregroundColor(coordinator.isCameraRunning ? .white : .black)
                        .cornerRadius(12)
                }

                Button {
                    coordinator.togglePrivacyLock()
                } label: {
                    Label(coordinator.isPrivacyLocked ? "Mở khóa ẩn" : "Khóa ẩn ngay", systemImage: coordinator.isPrivacyLocked ? "lock.open.fill" : "lock.shield.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(coordinator.isPrivacyLocked ? AppTheme.warning : AppTheme.surfaceElevated)
                        .foregroundColor(coordinator.isPrivacyLocked ? .black : AppTheme.textPrimary)
                        .cornerRadius(12)
                }
            }

            HStack(spacing: 10) {
                Button {
                    coordinator.triggerTeleport()
                } label: {
                    Label(coordinator.teleportState == .hidden ? "Xuất hiện" : "Dịch chuyển", systemImage: "sparkles")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(AppTheme.surfaceElevated)
                        .foregroundColor(AppTheme.textPrimary)
                        .cornerRadius(12)
                }
                .disabled(!coordinator.isCameraRunning)

                Button {
                    coordinator.startFixedBackgroundCapture()
                } label: {
                    Label("Chụp nền", systemImage: "camera.viewfinder")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(AppTheme.surfaceElevated)
                        .foregroundColor(AppTheme.textPrimary)
                        .cornerRadius(12)
                }
                .disabled(!coordinator.isCameraRunning)

                Button {
                    coordinator.toggleVideoRecording()
                } label: {
                    Label(coordinator.isRecordingVideo ? "Dừng ghi" : "Ghi MP4", systemImage: coordinator.isRecordingVideo ? "record.circle.fill" : "record.circle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(coordinator.isRecordingVideo ? AppTheme.danger : AppTheme.surfaceElevated)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }
                .disabled(!coordinator.isCameraRunning)
            }
        }
    }

    private var telemetryFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(coordinator.gestureLabel)
                .font(.caption)
                .foregroundColor(AppTheme.textPrimary)
            HStack {
                Text(coordinator.statusBanner)
                Spacer()
                Text(String(format: "AI %.0f ms • RAM %.0f MB • %@", coordinator.metrics.inferenceMs, coordinator.metrics.memoryMB, coordinator.metrics.thermalLevel))
            }
            .font(.caption2.monospacedDigit())
            .foregroundColor(AppTheme.textSecondary)
        }
        .padding(10)
        .background(AppTheme.surface)
        .cornerRadius(12)
    }
}