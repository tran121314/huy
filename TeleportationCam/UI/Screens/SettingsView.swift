import SwiftUI
import UniformTypeIdentifiers

public struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var coordinator: PipelineCoordinator
    @State private var pickingAudioFile = false

    public init() {}

    public var body: some View {
        NavigationStack {
            Form {
                Section("Cử chỉ & Hiệu ứng") {
                    Toggle("Bật dịch chuyển", isOn: $settings.enabled)
                    Toggle("Ẩn hoàn toàn (Complete Hide)", isOn: $settings.completeHide)
                    Toggle("Biến mất tức thì", isOn: $settings.quickDisappear)
                    Toggle("Ẩn ngay khi bật camera (Privacy Lock)", isOn: $settings.startHidden)

                    VStack(alignment: .leading) {
                        Text("Độ nhạy cử chỉ trán: \(Int(settings.gestureSensitivity * 100))%")
                        Slider(value: $settings.gestureSensitivity, in: 0...1)
                    }
                    VStack(alignment: .leading) {
                        Text(String(format: "Thời gian giữ cử chỉ: %.2f giây", settings.holdDuration))
                        Slider(value: $settings.holdDuration, in: 0.25...1.5, step: 0.05)
                    }
                    if !settings.quickDisappear {
                        VStack(alignment: .leading) {
                            Text(String(format: "Thời gian biến mất: %.2f giây", settings.disappearDuration))
                            Slider(value: $settings.disappearDuration, in: 0.3...0.7, step: 0.05)
                        }
                    }
                    VStack(alignment: .leading) {
                        Text(String(format: "Thời gian xuất hiện: %.2f giây", settings.appearDuration))
                        Slider(value: $settings.appearDuration, in: 0.2...1.5, step: 0.05)
                    }
                    VStack(alignment: .leading) {
                        Text("Cường độ ánh sáng (Glow): \(Int(settings.glowIntensity * 100))%")
                        Slider(value: $settings.glowIntensity, in: 0...1.5, step: 0.05)
                    }
                    VStack(alignment: .leading) {
                        Text("Mật độ hạt sáng (Particles): \(Int(settings.particleIntensity * 100))%")
                        Slider(value: $settings.particleIntensity, in: 0...1.5, step: 0.05)
                    }
                }

                Section("Camera & Hiệu năng") {
                    Picker("Camera mặc định", selection: $settings.defaultCamera) {
                        ForEach(CameraPosition.allCases, id: \.self) { pos in
                            Text(pos.displayName).tag(pos)
                        }
                    }
                    Toggle("Lật gương Camera trước", isOn: $settings.mirrorFront)
                    Toggle("Lật gương Camera sau", isOn: $settings.mirrorBack)
                    Toggle("Tự chụp nền khi phòng trống", isOn: $settings.autoBackground)
                    Toggle("Thích nghi ánh sáng nền", isOn: $settings.adaptBackgroundLight)
                    Picker("Chất lượng xử lý", selection: $settings.processingQuality) {
                        ForEach(ProcessingQuality.allCases, id: \.self) { q in
                            Text(q.displayName).tag(q)
                        }
                    }
                    Toggle("Tự giảm tải khi nóng máy / thiếu RAM", isOn: $settings.adaptiveQualityEnabled)
                    Toggle("Phản hồi rung (Haptics)", isOn: $settings.hapticFeedbackEnabled)
                }

                Section("Âm thanh hiệu ứng") {
                    Toggle("Bật âm thanh khi xuất hiện", isOn: $settings.soundEnabled)
                    VStack(alignment: .leading) {
                        Text("Âm lượng: \(Int(settings.soundVolume * 100))%")
                        Slider(value: $settings.soundVolume, in: 0...1)
                    }
                    Button("Nghe thử âm thanh") {
                        coordinator.soundEngine.playReturnCue(
                            volume: settings.soundVolume,
                            customPath: settings.customSoundPath,
                            hapticsEnabled: settings.hapticFeedbackEnabled
                        )
                    }
                    Button("Chọn tệp âm thanh cá nhân…") {
                        pickingAudioFile = true
                    }
                    if !settings.customSoundPath.isEmpty {
                        Button("Dùng âm thanh procedural mặc định", role: .destructive) {
                            settings.customSoundPath = ""
                        }
                    }
                }

                Section("Quyền riêng tư & Bản quyền") {
                    Text("100% xử lý offline trên thiết bị. Không gửi ảnh camera ra ngoài.")
                        .font(.caption)
                        .foregroundColor(AppTheme.textSecondary)
                    Text("Âm thanh mặc định được tổng hợp procedural nguyên bản bằng AVAudioEngine.")
                        .font(.caption)
                        .foregroundColor(AppTheme.textSecondary)
                    Button("Khôi phục mặc định", role: .destructive) {
                        settings.resetDefaults()
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.background.ignoresSafeArea())
            .navigationTitle("Cài đặt")
            .fileImporter(isPresented: $pickingAudioFile, allowedContentTypes: [.audio]) { result in
                if case .success(let url) = result {
                    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                        ?? FileManager.default.temporaryDirectory
                    if let saved = try? coordinator.soundEngine.validateAndImportAudio(from: url, destinationDirectory: dir) {
                        settings.customSoundPath = saved.path
                    }
                }
            }
        }
    }
}