# Báo cáo Tổng kết Porting — Teleportation Cam Native iOS

## 1. Phạm vi & Trạng thái Môi trường

- **Môi trường thực thi**: Windows 11 x64 (`Python 3.13.8`), **không có macOS, Xcode, iOS Simulator hay thiết bị iPhone kết nối trên máy host**.
- **Nguyên tắc trung thực**:
  - Toàn bộ mã nguồn native iOS, project Xcode (`TeleportationCam.xcodeproj`), bộ kiểm thử `XCTest` / `XCUITest`, tài nguyên `Assets.xcassets`, cấu hình build/export, và script CI/build macOS đã được hoàn thiện đầy đủ trong thư mục `ios/`.
  - **Không** tạo tệp `.ipa` giả hoặc chứng chỉ ký giả. Việc biên dịch Swift/Metal, chạy `xcodebuild test`, archive và ký xuất `.ipa` bắt buộc phải thực hiện trên macOS có Xcode 15/16 theo hướng dẫn trong `ios/README.md` và `ios/scripts/build_ipa.sh`.
  - Toàn bộ **88 tệp mã nguồn desktop** được giữ nguyên 100% (đã đối chiếu SHA-256 trước và sau triển khai: 0 byte thay đổi).

---

## 2. Những module đã hoàn thành (`ios/`)

| Nhóm | Tệp triển khai | Trách nhiệm |
| --- | --- | --- |
| **Phân tích & Tài liệu** | `PORTING_ANALYSIS.md`, `README.md`, `Documentation/TESTING_REPORT.md`, `FINAL_REPORT.md` | Kiến trúc, đối chiếu thuật toán, giới hạn phần cứng, hướng dẫn build & báo cáo |
| **Core & Orientation** | `Core/CanonicalTypes.swift`, `Core/OrientationNormalizer.swift` | Định nghĩa kiểu chuẩn, `BackgroundMetadata`, chuẩn hóa tọa độ 4 hướng & mirroring không lật kép |
| **Camera** | `Camera/CameraDeviceManager.swift`, `Camera/CameraEngine.swift` | AVFoundation discovery (`TrueDepth`, `UltraWide`, `Wide`, `Telephoto`), `hd1280x720 @ 30fps`, zoom, intrinsics, nhường quyền cho ARKit |
| **Camera Movement** | `CameraTracking/CameraMovementDetector.swift` | Kết hợp `CMMotionManager` (xoay/gia tốc) + Visual Block-Flow 160x90 (bắt tịnh tiến ngang/dọc/tiến-lùi khi gyro=0) + ARKit 6DoF + zoom/lens/orientation -> `STALE` |
| **Background** | `Background/FixedBackgroundCapturer.swift`, `InPlaceRoomScanner.swift`, `PanoramaBackgroundScanner.swift`, `DynamicBackgroundEngine.swift`, `BackgroundLightingAdapter.swift`, `BackgroundEngine.swift` | Fixed 12-frame mean + preview confirm, Quét tại chỗ 320x240, Panorama đa hướng chống parallax, Nền động 5s @ 12fps <=32MiB, Thích nghi ánh sáng LUT 4x4 |
| **Spatial (ARKit)** | `Spatial/SpatialCapabilityChecker.swift`, `Spatial/SpatialBackgroundEngine.swift` | Kiểm tra LiDAR thực tế; `.mesh` + `.sceneDepth` trên thiết bị có LiDAR; 2.5D keyframe projection giới hạn phạm vi trên thiết bị không LiDAR |
| **Gesture & Vision** | `Gesture/GestureGeometry.swift`, `Gesture/GestureStateMachine.swift`, `Vision/AppleVisionProvider.swift`, `Vision/MediaPipeVisionAdapter.swift` | Hình học 21 điểm tay & elip trán xoay theo đầu; State machine (`hold=0.5s`, `cooldown=1.2s`, `grace=0.16s`, `release=0.25s`); Apple Vision offline + adapter `MediaPipeTasksVision` |
| **Segmentation** | `Segmentation/PersonSegmentationEngine.swift` | `VNGeneratePersonSegmentationRequest` + `MaskRefiner` (lọc thời gian thích nghi + ramp + dilation 3x3 + Gaussian 5x5) |
| **Effects & Privacy** | `Effects/InstantTransmissionEngine.swift`, `Rendering/TeleportationShaders.metal`, `Rendering/FrameCompositor.swift`, `Privacy/PrivacyGuard.swift` | State machine 4 pha, Metal shader + CPU parity compositor, 54 hạt sáng, `Complete Hide`, Fail-Closed Privacy Lock (`neutralLockFrame`) |
| **Audio, Export, Perf, Settings** | `Audio/SoundEffectEngine.swift`, `Storage/BackgroundRepository.swift`, `Storage/VideoExportManager.swift`, `Performance/PerformanceMonitor.swift`, `Performance/AdaptiveQualityController.swift`, `Settings/AppSettings.swift` | Âm thanh procedural `AVAudioEngine` (không kèm MP3 Goku), lưu PNG+metadata atomic, xuất MP4 `AVAssetWriter` + Photos + Share, theo dõi FPS/RAM/Thermal |
| **App & SwiftUI UI** | `App/TeleportationCamApp.swift`, `PipelineCoordinator.swift`, `PipelineCoordinator+BackgroundActions.swift`, `PipelineCoordinator+FrameProcessing.swift`, `UI/Theme/AppTheme.swift`, `UI/Components/LivePreviewView.swift`, `UI/Screens/MainTabView.swift`, `HomeCameraView.swift`, `BackgroundManagerView.swift`, `SettingsView.swift`, `GalleryExportView.swift` | Giao diện Dark UI native iOS 4 tab đầy đủ chức năng thực tế, không có nút trang trí giả |
| **XCTests & Build** | `TeleportationCamTests/*.swift` (5 suites), `TeleportationCamUITests/TeleportationCamUITests.swift`, `TeleportationCam.xcodeproj/project.pbxproj`, `TeleportationCam.xcscheme`, `Configuration/*.xcconfig`, `ExportOptions-*.plist`, `Package.swift`, `project.yml`, `scripts/build_ipa.sh`, `ci/github-actions-ios-ipa.yml` | Project Xcode hoàn chỉnh + CI workflow |

---

## 3. Các thuật toán đã chuyển đổi & bảo toàn từ Desktop

- **`Background` (`FixedBackgroundCapturer`)**: Ngưỡng trống phòng nghiêm ngặt (`mask > 0.12 < 0.4%`, `mask > 0.65 < 0.05%`), kiểm tra `_same_scene` theo percentile 10/90 gain `[0.80, 1.25]` + median offset `<= 24` + phần dư `< 2.5`, trung bình 12 frame, `check_drift` với Safety dilation 9x9 và hysteresis `6/12`. Mở rộng thêm bước xem trước + xác nhận thủ công và lưu đủ `BackgroundMetadata`.
- **`RoomScan` (`InPlaceRoomScanner`)**: Lưới 320x240, vùng che từ mask + bounding box tay/mặt giãn 9x9, đồng bộ màu 3 kênh theo mẫu thưa `(x*7 + y*3) % 11 == 0`, streak 4 frame, vá vùng thiếu khi `>= 94%`, quét lại vùng chọn.
- **`RoomRecorder` / `LoopPlayer` (`DynamicBackgroundEngine`)**: Thời lượng 5.0s, 12 FPS, max 1280x720, giới hạn 32 MiB JPEG, kiểm tra vắng mặt người ở mọi frame, phát lặp crossfade smoothstep 0.5s.
- **`BackgroundLighting` (`BackgroundLightingAdapter`)**: Lưới 4x4 ô (160x96), tối thiểu 7 ô thuộc >= 3 góc phần tư, ramp offset `[-18, +18]` áp dụng riêng lên ảnh nền.
- **`tracking.py` (`GestureGeometry` & `GestureStateMachine`)**: Góc khớp PIP > 148°, tỷ lệ vươn > 1.10, gập áp út & út, khoảng cách 2 đầu ngón <= 0.34 * faceWidth, hệ trục trán xoay theo khuôn mặt, EMA `tau = 0.07s`, hysteresis `0.68/0.48`, `hold = 0.5s`, `cooldown = 1.2s`, `grace = 0.16s`, `release = 0.25s`.
- **`MaskSmoother` & `InstantTransmission`**: Temporal smoothing `0.90/0.65`, dilation 3x3, Gaussian 5x5, co foreground premultiplied, 54 hạt sáng, glow viền, flash tâm, `Complete Hide` (0 pixel sống khi ẩn).

---

## 4. Thay đổi & Khác biệt giữa Desktop và iOS

1. **Camera ảo hệ thống (`pyvirtualcam` / Windows Frame Server) -> Ứng dụng độc lập + Xuất MP4**: iOS không mở public API cho app bên thứ ba phát camera ảo vào FaceTime/Zoom. Phiên bản iOS xử lý live trực tiếp trong app và hỗ trợ quay/xuất video MP4 (`AVAssetWriter`), lưu vào Photos và chia sẻ.
2. **Quản lý chuyển động 6DoF trên điện thoại**: Bổ sung `CameraMovementDetector` (IMU + Visual Block-Flow + ARKit Pose + Zoom/Lens/Orientation), `PanoramaBackgroundScanner` và `SpatialBackgroundEngine` — không giả định camera cố định như desktop.
3. **Âm thanh bản quyền**: Loại bỏ `goku-instant-transmission.mp3` khỏi bản iOS; thay bằng bộ tổng hợp âm thanh procedural nguyên bản (`AVAudioEngine`) + tùy chọn người dùng tự chọn tệp âm thanh cá nhân hợp pháp.
4. **Vision Framework mặc định offline**: Sử dụng `VNDetectHumanHandPoseRequest`, `VNDetectFaceLandmarksRequest` và `VNGeneratePersonSegmentationRequest` chạy offline ngay khi cài app, đồng thời giữ `MediaPipeVisionAdapter` cho cấu hình SPM tùy chọn.

---

## 5. Các API Native iOS đã sử dụng

- `SwiftUI`, `Combine`
- `AVFoundation` (`AVCaptureSession`, `AVCaptureDevice.DiscoverySession`, `AVCaptureVideoDataOutput`, `AVAssetWriter`, `AVAudioEngine`, `AVAudioPlayerNode`)
- `Vision` (`VNDetectHumanHandPoseRequest`, `VNDetectFaceLandmarksRequest`, `VNGeneratePersonSegmentationRequest`)
- `ARKit` (`ARSession`, `ARWorldTrackingConfiguration`, `ARMeshAnchor`, `.sceneDepth`)
- `CoreMotion` (`CMMotionManager`)
- `Metal` (`MTLComputePipelineState`, `CVMetalTextureCache`, `.metal` compute kernel)
- `CoreImage`, `CoreVideo`, `CoreGraphics`, `simd`, `CryptoKit`, `Photos`, `UIKit` (haptics, image encoding)

---

## 6. Kết quả Kiểm thử Thực tế trên Host hiện tại

### Đã thực thi trên Windows Host (`python ios/scripts/verify_ios_project.py`)
- **Desktop Immutability**: **PASS** — 88/88 tệp desktop nguyên vẹn (SHA-256 trùng khớp 100%, 0 byte thay đổi).
- **Encoding & Line Endings**: **PASS** — 64 tệp cấu hình/mã nguồn không chứa UTF-8 BOM và dùng chuẩn LF cho `.sh`/`.pbxproj`/`.plist`/`.xcscheme`.
- **Xcode Project Structural Integrity**: **PASS** — `TeleportationCam.xcodeproj/project.pbxproj` (`objectVersion = 56`) có 49 file references hợp lệ trên đĩa, 150 UUID 24-hex duy nhất, đầy đủ 3 targets (`TeleportationCam`, `TeleportationCamTests`, `TeleportationCamUITests`) và shared scheme `TeleportationCam.xcscheme`.
- **Plist & XML Validation**: **PASS** — `Info.plist`, `ExportOptions-Development.plist`, `ExportOptions-AdHoc.plist`, `TeleportationCam.xcscheme` parse hợp lệ, có đủ `NSCameraUsageDescription`, `NSMotionUsageDescription`, `NSPhotoLibraryAddUsageDescription`.
- **Swift / Metal Syntax & Modularity**: **PASS** — 45 tệp Swift/Metal (8.469 dòng, tối đa 465 dòng/tệp), cân bằng ngoặc hợp lệ, 0 `TODO`/`FIXME`/placeholder.
- **License & Build Honesty**: **PASS** — Không chứa MP3 Goku, không tạo tệp `.ipa` giả.

### Chưa thực thi (Cần macOS + Xcode + iPhone thật)
- **Simulator Tests (`xcodebuild test`)**: Chưa chạy vì môi trường hiện tại là Windows.
- **Physical Device Tests (iPhone thường & iPhone Pro có LiDAR)**: Chưa đo được trên thiết bị thật các chỉ số **FPS thực tế**, **độ trễ xử lý (ms)**, **RAM tiêu thụ (MB)**, **nhiệt độ / CPU / GPU** khi chạy liên tục. (Mục tiêu thiết kế trong code: `1280x720 @ 30 FPS` ở chế độ `.smooth`, tự động hạ xuống inference width `512/416/320` và `segmentationEvery = 2/3` khi `thermalState` tăng).

---

## 7. Khả năng hoạt động khi xoay camera & Giới hạn Panorama / Spatial Scan

- **Xoay & dịch chuyển camera**: `OrientationNormalizer` chuẩn hóa đồng bộ frame, mask, landmarks và background cho cả 4 hướng (`Portrait`, `PortraitUpsideDown`, `LandscapeLeft`, `LandscapeRight`) và tách biệt hoàn toàn hệ tọa độ Front (mirrored) vs Back (non-mirrored). Khi camera xoay > 3.5°, dịch chuyển tịnh tiến (bắt qua Visual Block-Flow dù không xoay), đổi zoom > 0.03x hoặc đổi ống kính, nền Fixed lập tức chuyển sang `STALE` và `PrivacyGuard` fail-closed về Neutral Lock Frame nếu đang ẩn/khóa.
- **Giới hạn của Panorama Scan**: Chỉ ghép hợp lệ khi xoay điện thoại quanh một điểm cố định. Khi người dùng dịch chuyển tịnh tiến lớn (vượt `0.08 m` hoặc sai lệch chồng lấp > `19.0` luma), thuật toán từ chối ghép do parallax 3D và yêu cầu chuyển sang `Spatial Scan`. Khi góc nhìn thực tế quay ra ngoài vùng sector đã quét, renderer trả về `nil` (fail-closed) và yêu cầu quét bổ sung.
- **Giới hạn của Spatial Scan & Khác biệt LiDAR vs Non-LiDAR**:
  - **Có LiDAR (iPhone Pro)**: Dùng `ARWorldTrackingConfiguration` với `.mesh` + `.sceneDepth`, lưu keyframe kèm bản đồ độ sâu thực để tái chiếu 3D khi dịch chuyển, chịu phạm vi rộng hơn (`~0.40 m / 20°` quanh keyframe gần nhất) và phát hiện vùng che khuất thiếu dữ liệu (`coverage < 0.90`).
  - **Không có LiDAR**: Chỉ dùng 6DoF pose + keyframe 2.5D với phạm vi tin cậy hẹp (`0.25 m / 16°`); **không** tạo mesh 3D hoàn chỉnh. Khi vượt quá vùng quét hoặc mất tracking ARKit (`.limited`/`.notAvailable`), hệ thống đánh dấu không đủ tin cậy và fail-closed.
  - **Camera trước**: Không hỗ trợ `ARWorldTrackingConfiguration`; bị khóa không cho chọn `Spatial Mode`.

---

## 8. Kết quả Build & Trạng thái Ký ứng dụng (IPA)

- **Build & Archive trên Windows**: Không thể thực hiện (`xcodebuild` chỉ có trên macOS).
- **Trạng thái Ký & Đường dẫn IPA**: **Chưa tạo tệp `.ipa`** trên máy Windows này. Không có chứng chỉ Apple Distribution / Development trên môi trường hiện tại.
- **Bước người dùng cần thực hiện trên macOS để xuất IPA**:
  1. Mở `ios/TeleportationCam.xcodeproj` trên Xcode (hoặc dùng `ios/scripts/build_ipa.sh`).
  2. Đăng nhập Apple ID / Team trong **Signing & Capabilities** và đặt `PRODUCT_BUNDLE_IDENTIFIER` duy nhất nếu cần.
  3. Chạy `DEVELOPMENT_TEAM="<TEAM_ID>" bash ios/scripts/build_ipa.sh` để tự động chạy test, archive bản Release và xuất IPA đã ký tại `ios/build/ipa/TeleportationCam.ipa`.