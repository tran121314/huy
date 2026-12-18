# Teleportation Cam — Native iOS

Phiên bản native iOS của **Teleportation Cam** viết bằng **Swift / SwiftUI / AVFoundation / Vision / ARKit / CoreMotion / Metal / AVAudioEngine**, nằm độc lập hoàn toàn trong thư mục `ios/` và giữ nguyên toàn bộ mã nguồn desktop.

## Kiến trúc & Tính năng

- **Camera Engine**: AVFoundation `AVCaptureSession` hỗ trợ camera trước (`TrueDepth`) và camera sau (`Ultra Wide`, `Wide`, `Telephoto`), chuyển đổi ống kính, zoom factor, trích xuất `CameraIntrinsicsMatrix`, và chuẩn hóa hệ tọa độ `OrientationNormalizer` cho cả 4 hướng (`Portrait`, `PortraitUpsideDown`, `LandscapeLeft`, `LandscapeRight`) không bị double-mirror.
- **Camera Movement Detection**: Kết hợp `CMMotionManager` (quaternion xoay + gia tốc rung), **Visual Block-Flow** trên vùng nền ngoài mask (bắt chuyển động tịnh tiến trái/phải/lên/xuống/tiến/lùi ngay cả khi gyro = 0), ARKit 6DoF pose, và theo dõi zoom/ống kính/orientation -> tự động chuyển nền sang `STALE` và yêu cầu chụp/quét lại.
- **4 Chế độ Background + Nền động**:
  - `Fixed`: Kiểm tra phòng trống, ổn định 2s, trung bình 12 frame, xem trước & xác nhận, lưu metadata đầy đủ, kiểm tra trôi nền & thích nghi ánh sáng `BackgroundLightingAdapter`.
  - `In-Place Scan`: Quét nền tại chỗ lưới 320x240 khi vẫn ngồi trước camera, hỗ trợ vá vùng thiếu (`>= 94%`) và khoanh vùng quét lại.
  - `Panorama Scan`: Quét nhiều hướng xoay quanh một điểm, từ chối tịnh tiến parallax lớn và yêu cầu quét bổ sung các hướng còn thiếu.
  - `Spatial Scan (ARKit)`: Kiểm tra phần cứng thực tế — bật `ARMeshAnchor` + `.sceneDepth` trên thiết bị có LiDAR; dùng 2.5D pose-indexed keyframes với giới hạn parallax an toàn trên thiết bị không có LiDAR.
  - `Dynamic Background`: Ghi 5 giây @ 12 FPS (max 1280x720, JPEG 90%, giới hạn 32 MiB), phát lặp với smoothstep 0.5s.
- **Gesture & Segmentation**: Hình học 21 điểm tay + trán xoay theo đầu (`GestureGeometry`), state machine độc lập (`hold = 0.5s`, `cooldown = 1.2s`, `grace = 0.16s`, `release = 0.25s`), làm mượt mask thời gian + giãn biên + Gaussian blur (`MaskRefiner`), cùng adapter tùy chọn cho `MediaPipeTasksVision`.
- **Effects & Fail-Closed Privacy Lock**: 4 pha `InstantTransmission`, Metal shader + CPU parity compositor, chế độ `Complete Hide` (0 pixel camera sống khi `HIDDEN`) và `PrivacyGuard` fail-closed (xuất màn hình khóa trung tính nếu nền thiếu, `STALE`, hoặc mất định vị Spatial).
- **Audio & Export**: Tổng hợp âm thanh procedural nguyên bản bằng `AVAudioEngine` (không kèm tệp âm thanh bản quyền Goku), xuất video MP4 (`AVAssetWriter`), lưu Photos & chia sẻ.

## Cách lấy & cài file IPA để test trên iPhone

### Cách 1: Không cần máy Mac (dùng GitHub Actions `macos-15` + Sideloadly / AltStore trên Windows)

1. Copy tệp `ios/ci/github-actions-ios-ipa.yml` thành `.github/workflows/ios.yml` trên repo GitHub của bạn rồi push lên GitHub.
2. Vào tab **Actions** trên GitHub -> chọn workflow **Build & Export iOS Teleportation Cam IPA** -> bấm **Run workflow**.
3. Sau khi hoàn tất, tải artifact **`TeleportationCam-iOS-IPA`** để nhận tệp `TeleportationCam-unsigned.ipa` (đã biên dịch `arm64` thật bằng Xcode 16).
4. Trên Windows, mở **Sideloadly** hoặc **AltStore**, cắm iPhone, nhập Apple ID cá nhân (miễn phí) để ký và cài `TeleportationCam-unsigned.ipa` vào máy.
5. Trên iPhone, vào **Cài đặt -> Cài đặt chung -> Quản lý VPN & Thiết bị** để tin cậy chứng chỉ Apple ID, và bật **Chế độ nhà phát triển (Developer Mode)** nếu dùng iOS 16+.

### Cách 2: Build trực tiếp trên máy Mac (Xcode 15 / 16, iOS SDK 17+)

```bash
cd ios

# Xuất IPA ký ad-hoc để cài qua Sideloadly / AltStore (không cần Team trả phí):
bash scripts/build_ipa.sh
# -> Đầu ra: ios/build/ipa/TeleportationCam-unsigned.ipa

# Hoặc xuất IPA đã ký Apple Developer để cài trực tiếp qua Xcode / Apple Configurator:
DEVELOPMENT_TEAM="<YOUR_TEAM_ID>" PRODUCT_BUNDLE_IDENTIFIER="com.yourname.teleportationcam" bash scripts/build_ipa.sh
# -> Đầu ra: ios/build/ipa/TeleportationCam.ipa
```

## Tùy chọn tích hợp MediaPipeTasksVision

Ứng dụng mặc định chạy hoàn toàn bằng Apple `Vision` framework offline. Nếu muốn bật `MediaPipeTasksVision` qua Swift Package Manager:
1. Mở Xcode -> **File -> Add Package Dependencies...** -> `https://github.com/google-ai-edge/mediapipe`.
2. Chọn sản phẩm `MediaPipeTasksVision` cho target `TeleportationCam`.
3. Chạy `bash ios/scripts/fetch_mediapipe_models.sh` để tải và kiểm tra SHA-256 các tệp `.task` vào `TeleportationCam/Resources/Models/`.
