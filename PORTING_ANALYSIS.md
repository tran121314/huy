# Phân tích Porting Teleportation Cam (Desktop sang Native iOS)

Tài liệu phân tích kỹ thuật toàn diện trước khi triển khai phiên bản native iOS tại `ios/`. Toàn bộ phân tích dựa trên việc đọc trực tiếp 22 module `animecam/`, 5 file `native/`, 15 bộ kiểm thử `tests/`, cùng `README.md`, `CHANGELOG.md`, `THIRD_PARTY_NOTICES.md`, `docs/VALIDATION.md`, `requirements.txt`, `requirements-lock.txt` và `models/checksums.json`.

---

## 1. Sơ đồ kiến trúc hiện tại (Desktop v0.8.1)

```mermaid
flowchart TD
    UI["MainWindow / ScanDialog / MotionDialog (PySide6)"] -->|command / configure| PL["Pipeline (QThread)"]
    UI -->|poll 16ms take_packet| PKT["Packet (single-slot atomic)"]
    PL --> PKT

    CAM["Camera (AVFoundation dylib / Windows FrameServer DLL / DirectShow)"] -->|single latest frame| PL
    PL -->|640px RGB| TRK["Tracker (MediaPipe HandLandmarker + FaceLandmarker)"]
    PL -->|256x144 RGB| SEG["Segmenter (MediaPipe SelfieSegmenter + MaskSmoother)"]

    TRK -->|Observation| GG["GestureGate (hold=0.5s, cooldown=1.2s, grace=0.16s, release=0.25s)"]
    TRK -->|hands + face| RS["RoomScan (320x240 grid)"]
    TRK -->|hands + face| RR["RoomRecorder (5s @ 12fps JPEG <=32MiB)"]

    SEG -->|alpha mask| BG["Background (auto 2s + 12-frame mean + drift check)"]
    SEG -->|alpha mask| RS
    SEG -->|alpha mask| RR
    SEG -->|alpha mask| BL["BackgroundLighting (4x4 tiles, +-18 LUT)"]

    GG -->|triggered| EFF["InstantTransmission (VISIBLE / DISAPPEARING / HIDDEN / APPEARING)"]
    BG -->|saved image / motion LoopPlayer| PL
    BL -->|adjusted bg| PL
    PL -->|privacy_locked / complete_hide| EFF

    EFF -->|output BGR| OUT1["VirtualCamera (OBS pyvirtualcam)"]
    EFF -->|output BGR| OUT2["WindowsCameraOutput (NV12 named pipe -> MFVirtualCamera)"]
    EFF -->|preview BGR| UI
    PL -->|return_sound signal| SND["SoundPlayer (sounddevice + soundfile)"]
```

```mermaid
sequenceDiagram
    participant C as Camera Thread
    participant P as Pipeline QThread
    participant V as Vision (MediaPipe)
    participant E as InstantTransmission
    participant O as VirtualCam / UI

    C->>P: next_frame_state(sequence) -> (seq, ts, BGR)
    P->>V: Tracker.process(rgb, ts_ms, sensitivity)
    P->>V: Segmenter.process(256x144, ts_ms, output_size)
    P->>P: GestureGate.update(score, now)
    P->>P: Background / RoomScan / RoomRecorder / Lighting
    alt privacy_locked == true
        P->>O: saved_background OR _privacy_frame() (0 live pixels)
    else unlocked
        P->>E: render(frame, mask, saved_bg, now, settings)
        E->>O: composited output (complete_hide => bg only when HIDDEN)
    end
```

---

## 2. Danh sách toàn bộ tính năng desktop (v0.1.1 -> v0.8.1)

1. **Điều khiển camera & đa nền tảng**:
   - Windows Shared Mode (`MF_DEVSOURCE_ATTRIBUTE_FRAMESERVER_SHARE_MODE=1` qua `shared_camera.dll`), Windows Compatibility Mode (`DirectShow` / `MSMF`), macOS AVFoundation (`macos_camera.dylib` + kiểm tra/xin quyền camera).
   - Chọn thiết bị theo stable unique ID, giữ kết nối và tự reconnect với backoff `(0.5, 1, 2, 3)` giây.
   - Lật gương (`mirror`), cấu hình độ phân giải/FPS ở chế độ Compatibility.
2. **Nhận diện cử chỉ dịch chuyển (Instant Transmission Gesture)**:
   - Hai bàn tay (tối đa 21 landmarks/tay) + khuôn mặt (478 landmarks).
   - Đưa đầu ngón trỏ và ngón giữa (duỗi thẳng, khép gần nhau, áp út & út gập) vào vùng elip trán chuẩn hóa theo khuôn mặt, giữ 0.5 giây.
   - Yêu cầu hạ tay (`release` latch 0.25s) và cooldown 1.2s trước lần kích hoạt tiếp theo.
3. **Tách nền người (Person Segmentation)**:
   - `selfie_segmenter.tflite` tại 256x144 + `MaskSmoother` (lọc thời gian thích nghi + dilation 3x3 + Gaussian blur 5x5 + ramp `(c - 0.15) / 0.65`).
   - Hỗ trợ tần suất chạy mỗi 1, 2, hoặc 3 frame (`segmentation_every`).
4. **Hiệu ứng dịch chuyển (`InstantTransmission`)**:
   - 4 trạng thái: `VISIBLE`, `DISAPPEARING`, `HIDDEN`, `APPEARING`.
   - Biến mất tức thì (`quick_disappear`) hoặc biến mất có hoạt ảnh co ngang/dọc + dịch chuyển + glow viền + 54 hạt sáng tỏa tròn + flash tâm + biến dạng sóng sin.
   - Xuất hiện lại có hòa trộn/giải mã khung + glow 0.4x + 18 hạt sáng vệt dọc + phát âm thanh.
5. **Chế độ ẩn hoàn toàn & Khóa riêng tư (Complete Hide & Privacy Lock)**:
   - `complete_hide`: Khi `HIDDEN`, xuất 100% ảnh nền đã lưu, tuyệt đối không lấy pixel từ camera hay phụ thuộc mask.
   - `F10` / Khóa ẩn (`privacy_locked`) + `start_hidden` (`Ẩn ngay khi bật camera`): khóa tức thì kể cả khi chưa có ảnh nền (xuất biểu tượng ổ khóa `_privacy_frame`), tạm dừng cử chỉ, ẩn inset debug.
   - `F8` hiện ngay không hiệu ứng/âm thanh; `F9` kích hoạt dịch chuyển.
6. **Quản lý ảnh nền tĩnh**:
   - Tự chụp nền trống (`update_auto`: chờ cảnh không có người ổn định 2.0s, trung bình cộng 12 frame).
   - Chụp thủ công (`Ctrl+B` / nút Chụp nền trống: đếm ngược 3.0s rồi lấy trung bình 12 frame).
   - Phát hiện trôi nền (`check_drift`: so sánh vùng nền ngoài mask giãn 9x9, ngưỡng sáng > 22 hoặc cấu trúc > 16, hysteresis 6/12).
   - Thích nghi ánh sáng khi ẩn (`BackgroundLighting`: 4x4 ô, offset `[-18, +18]` áp dụng LUT lên riêng ảnh nền).
   - Lưu/mở PNG lossless (`read_background`, `write_background` ghi nguyên tử), nhớ nền theo `SHA256(camera_device_id)`, quên nền.
7. **Quét nền tại chỗ (`RoomScan`)**:
   - Người dùng ngồi trước webcam nghiêng trái/phải để lộ nền bị che; lưới 320x240, lọc màu theo trung vị kênh màu trên điểm mẫu thưa, streak 4 frame ổn định, mở khóa vá vùng thiếu (`inpaint`) khi đạt `>= 94%`, khoanh vùng quét lại (`rescan`), xem trước & xác nhận trước khi áp dụng.
8. **Nền động (`RoomRecorder` & `LoopPlayer`)**:
   - Tự khóa ẩn khi bắt đầu ghi; chờ 0.8s phòng trống, ghi 5.0 giây @ 12 FPS (tối đa 1280x720, JPEG 90%, giới hạn 32 MiB RAM); tự hủy ghi nếu phát hiện người ở bất kỳ frame nào, gián đoạn > 0.4s hoặc cảnh đổi > 25%.
   - Xem lại + kéo timeline frame + phát lặp với chuyển mượt 0.5s cuối-đầu (`smoothstep`), chuyển lại nền tĩnh khi cần.
9. **Camera ảo & Desktop integration**:
   - Windows 11 Media Foundation Virtual Camera (`MFCreateVirtualCamera` + COM source DLL + named pipe NV12) hoặc OBS Virtual Camera (`pyvirtualcam`).
   - Tray icon, single-instance IPC (`InstanceBroker`), startup registry, global hotkeys (`Ctrl+Shift`/`Ctrl+Alt`/`Alt+Shift` + `F8/F9/F10`).
10. **Âm thanh**:
    - Phát MP3/WAV/OGG/FLAC không chặn luồng chính qua `sounddevice` + `soundfile`, chọn thiết bị phát, chỉnh âm lượng, nghe thử.

---

## 3. Phân tích logic từng module

### Nhóm `animecam/`
| Module | Trách nhiệm & Logic cốt lõi |
| --- | --- |
| `app.py` | Entry point Qt, thiết lập log xoay vòng, `InstanceBroker`, smoke test `--runtime-smoke` / `--ui-smoke`. |
| `config.py` | `Settings` dataclass bất biến cùng validation chặt khoảng giá trị (`width >= 160`, `fps 5..60`, `disappear 0.3..0.7`, `appear 0.2..1.5`, `sensitivity 0..1`, `glow 0..1.5`, `segmentation_every in (1,2,3)`). |
| `camera.py` | Luồng đọc độc lập giữ đúng 1 frame mới nhất (`_latest`), reconnect backoff `(0.5, 1, 2, 3)` cho shared camera, phát hiện stall > 3s. |
| `shared_camera.py` | Adapter `ctypes` gọi `shared_camera.dll` (Windows) hoặc `macos_camera.dylib` (macOS); quản lý cấp quyền macOS AVFoundation. |
| `pipeline.py` | `Pipeline(QThread)`: điều phối camera -> resize inference -> Tracker -> Segmenter -> GestureGate -> RoomRecorder / RoomScan / Background -> Lighting -> PrivacyLock / Effect -> VirtualCamera + Packet UI. |
| `tracking.py` | `gesture_geometry` (hình học 21 điểm tay & elip trán từ 478 điểm mặt), `GestureGate` (EMA + hysteresis + grace + release latch + cooldown), `Tracker` (MediaPipe Tasks VIDEO), `draw_debug`. |
| `segmentation.py` | `Segmenter` (`ImageSegmenter` VIDEO) + `MaskSmoother` (temporal blend, ramp, dilate 3x3, Gaussian 5x5, resize). |
| `background.py` | `Background` (auto capture 2s + manual 3s + 12-frame mean + drift hysteresis) và `replace_person` (`cv2.blendLinear`). |
| `background_file.py` | Đường dẫn theo `SHA256(device_id)`, kiểm tra header PNG `IHDR`, giới hạn 16M pixels / 64 MiB, ghi atomic qua file tạm. |
| `lighting.py` | `BackgroundLighting`: lưới 4x4 ô trên 160x96, cần `>= 7` ô hợp lệ thuộc `>= 3` góc phần tư, đồng thuận +-3 luma, clamp `[-18, +18]`, ramp tối đa +-2/lần. |
| `room_scan.py` | `RoomScan`: lưới 320x240, vùng che từ mask > 0.015 + bounding box tay/mặt + dilate 9x9, hiệu chỉnh màu 3 kênh, streak 4, `rescan`, `fill` (`>= 94%` dùng `INPAINT_TELEA`). |
| `motion.py` | `RoomRecorder` & `LoopPlayer` & `RoomLoop`: 5s @ 12fps, <= 1280x720, JPEG 90%, max 32 MiB, smoothstep crossfade 0.5s cuối-đầu, cache giải mã 2 frame. |
| `motion_ui.py` | `MotionDialog`: khóa ẩn khi bấm ghi, progress, play/pause + timeline scrubber từng frame trước khi áp dụng. |
| `effects/base.py` & `effects/instant.py` | Contract `Effect` và `InstantTransmission`: state machine 4 pha, warp premultiplied foreground, 54 particles hạt cố định seed 42, glow + radial flash + sin displacement, complete hide. |
| `sound.py` | `load_sound` (validate < 8 MB, 1-2 kênh, 8-96 kHz, 0..10s) và `SoundPlayer` (queue size 1 trên thread riêng). |
| `virtual_camera.py` & `windows_output.py` | Xuất frame ra OBS (`pyvirtualcam`) hoặc chuyển BGR -> NV12 letterbox 1280x720 đẩy vào named pipe của Windows 11 Virtual Camera. |
| `desktop.py` & `hotkeys.py` | Windows Run registry (`--tray`), `InstanceBroker` (`QLocalServer`/`QLocalSocket`), `RegisterHotKey` toàn cục trên Win32. |
| `models.py` | Kiểm tra sự tồn tại và SHA-256 của 3 model MediaPipe trong `models/checksums.json`. |
| `ui.py` | Toàn bộ giao diện Qt (light theme `Calibri`, Preview, Controls, Tabs Camera/Hiệu ứng/Âm thanh/Cài đặt, Dialog Ảnh nền, Quét nền, Nền động, Tray). |

### Nhóm `native/` & `tests/`
- `native/macos_camera.mm`: Mẫu AVFoundation (`AVCaptureSession`, `kCVPixelFormatType_32BGRA`, `AVCaptureSessionPreset1280x720`, quyền camera) — là tài liệu tham khảo trực tiếp cho lớp AVFoundation trên iOS.
- `native/shared_camera.cpp`, `virtual_camera_bridge.h`, `virtual_camera_output.cpp`, `virtual_camera_source.cpp`: Hạ tầng Media Foundation & COM Windows 11 Frame Server (không áp dụng cho iOS).
- `tests/test_*.py` (15 files): Kiểm thử đơn vị & tích hợp cho toàn bộ state machine, thuật toán ảnh, giới hạn bộ nhớ, fail-closed privacy, pipeline reconnect/format change, UI wiring.

---

## 4. Các thuật toán phải được bảo toàn

1. **Tự động phát hiện phòng trống & ổn định (`Background`)**:
   - Điều kiện trống nghiêm ngặt (`_auto_empty`): `!trackedPerson && finite(mask) && mean(mask > 0.12) < 0.004 && mean(mask > 0.65) < 0.0005`.
   - Điều kiện trống thủ công: `!trackedPerson && finite(mask) && mean(mask > 0.40) <= 0.025`.
   - Ngưỡng độ sáng trung bình trên luma `160x90`: `8 < mean < 247`.
   - `_same_scene(cur, ref)`: tính percentile 10 & 90; `gain = (curHigh - curLow) / (refHigh - refLow)` khi `refHigh - refLow > 15` (mặc định 1.0); bắt buộc `0.8 <= gain <= 1.25`; `offset = median(cur - ref * gain)` với `|offset| <= 24`; phần dư `mean(|diff - offset|) < 2.5` và `mean(|diff - offset| > 10) < 0.02`.
   - So sánh với cả frame trước (`dt <= 0.35s`) VÀ anchor cố định để chặn chuyển động camera tích lũy chậm.
   - Chờ ổn định liên tục `2.0s` (auto) hoặc `3.0s` (manual), rồi trung bình cộng `12` frame.
2. **Kiểm tra trôi nền (`check_drift`)**:
   - Trên lưới `160x90`, dilate mask `(mask > 0.08)` với kernel `9x9` làm vùng an toàn; cần tối thiểu `12%` pixel an toàn.
   - `illumination = |median(live - bg)| > 22` hoặc `structure = mean(|diff - median(diff)|) > 16`.
   - Bộ đếm hysteresis `[0, 12]`: tăng 1 khi drift, giảm 1 khi bình thường; cảnh báo khi `>= 6`, xóa cảnh báo khi về `0`.
3. **Thích nghi ánh sáng (`BackgroundLighting`)**:
   - Lấy mẫu mỗi `0.20s` (hết hạn nếu ngắt > `0.60s`) trên `160x96`, chia `4x4` ô (`40x24`), loại vùng mask > 0.08 giãn `9x9` và pixel gần bão hòa (`ref in [12, 243]`, `luma in [6, 249]`).
   - Ô hợp lệ cần `>= 65%` pixel an toàn và `>= 85%` mẫu trong khoảng `+-5` quanh trung vị ô.
   - Cần `>= 7` ô hợp lệ, `|target| <= 18`, ít nhất `max(7, 0.8 * count)` ô nằm trong `+-3` quanh `target` và phủ `>= 3` góc phần tư.
   - Cần 3 lần lấy mẫu liên tiếp khớp trong `+-2`, sau đó trượt mượt `step = clamp(delta * 0.35, -2, 2)` và áp dụng LUT đồng nhất lên ảnh nền gốc.
4. **Quét nền tại chỗ (`RoomScan`)**:
   - Lưới `320x240`, mẫu màu phân tán `(x * 7 + y * 3) % 11 == 0`, vùng che = `(mask > 0.015)` + bounding box hands & face + giãn `9x9`.
   - Cần vùng chồng lấp tối thiểu `min(0.04, 0.25 * knownRatio)`, tính median offset RGB, từ chối nếu `max(|offset|) > 24` hoặc tỷ lệ pixel lệch > 18 vượt `0.22`.
   - Streak ổn định `4` frame (`max_channel_diff <= 10`). Vá vùng thiếu mở khóa khi `coverage >= 0.94`.
5. **Nền động (`RoomRecorder` & `LoopPlayer`)**:
   - `DURATION = 5.0s`, `CLEAR_SECONDS = 0.8s`, `SAMPLE_FPS = 12`, `MAX_BYTES = 32 MiB`, `BLEND = 0.5s`, độ phân giải mã hóa tối đa `1280x720`.
   - Phép lặp vị trí `t = BLEND + elapsed % (DURATION - BLEND)` với smoothstep `w = f * f * (3 - 2 * f)` ở đoạn giao `0.5s` cuối-đầu.
6. **Hình học cử chỉ & State Machine (`gesture_geometry` + `GestureGate`)**:
   - Ngón duỗi: góc khớp `PIP` `(mcp - pip, tip - pip) > 148°` và `||tip - wrist|| / ||pip - wrist|| > 1.10`.
   - Trỏ `(5,6,7,8)` & giữa `(9,10,11,12)` duỗi; áp út `(13..16)` & út `(17..20)` gập; khoảng cách 2 đầu ngón `<= 0.34 * faceWidth`.
   - Hệ trục trán xoay theo đầu: `vertical = f[152] - f[10]`, `down = unit(vertical)`, `across = (down.y, -down.x)`, `center = (f[10] + f[151]) * 0.5`, `rx = faceWidth * (0.30 + 0.18 * sens)`, `ry = faceHeight * (0.13 + 0.09 * sens)`.
   - `score = clip(1.4 - max(radii) * 0.65, 0, 1)`.
   - `GestureGate`: EMA `tau = 0.07s`, ngưỡng vào `0.68` / giữ `0.48`, `hold = 0.5s`, `cooldown = 1.2s`, `grace = 0.16s`, `release = 0.25s` (yêu cầu `score < 0.35`), credit giới hạn `min(dt, 0.10)` chỉ khi frame trước có tracking và `dt <= grace`.
7. **Làm mượt Mask (`MaskSmoother`)**:
   - `weight = (|c - prev| > 0.25) ? 0.90 : 0.65`; `alpha = clip((c - 0.15) / 0.65, 0, 1)`; `dilate(3x3)` -> `GaussianBlur(5x5, 0.8)` -> resize.
8. **Hiệu ứng & Complete Hide (`InstantTransmission`)**:
   - 4 pha, easing smoothstep `e = p^2 * (3 - 2p)`.
   - Co ảnh foreground premultiplied (`sx = 1 - 0.65*c`, `sy = 1 - 0.12*c`, `shift = +-0.13*w*c`) quanh tâm khối `(cx, cy)` của mask.
   - Viền năng lượng (`morph_gradient 5x5` + `blur 17x17`), 54 hạt sáng (18 khi xuất hiện) theo 4 tham số hạt ngẫu nhiên cố định, chớp sáng radial Gaussian `exp(-((p-0.45)/0.16)^2)`, biến dạng sóng sin ngang khi biến mất.
   - **Complete Hide / Privacy Lock**: Không lấy bất kỳ pixel nào từ frame camera sống khi `HIDDEN` hoặc `privacy_locked`.

---

## 5. Những thư viện không thể sử dụng trực tiếp trên iOS

1. **`PySide6-Essentials` / `shiboken6` (Qt Desktop)**: Không có runtime Qt chính thức cho App Store iOS, không phù hợp UI/UX native iOS.
2. **`opencv-contrib-python` (OpenCV desktop wheel)**: Kích thước binary lớn, không tối ưu trực tiếp cho `CVPixelBuffer` / Metal zero-copy trên iOS và dư thừa với Core Image / Accelerate / Metal / Vision.
3. **`pyvirtualcam` (GPLv2) & OBS CMIO Extension**: Không khả dụng trên iOS; iOS không cho app bên thứ ba đăng ký camera ảo toàn hệ thống cho FaceTime/Zoom qua public API. Ngoài ra GPLv2 gây xung đột phân phối App Store.
4. **`sounddevice` (PortAudio) & `soundfile` (libsndfile)**: Thư viện C desktop cho audio I/O, không tích hợp `AVAudioSession` của iOS.
5. **`matplotlib` / `numpy` / `PyInstaller` / `NSIS`**: Hạ tầng Python desktop.
6. **Win32 API (`user32`, `winreg`), Windows Media Foundation (`mfvirtualcamera.h`, `shared_camera.cpp`) & macOS `macos_camera.mm` C-ABI `dylib`**: Không biên dịch được trên iOS.

---

## 6. Công nghệ native thay thế trên iOS

| Thành phần Desktop | Thay thế Native iOS |
| --- | --- |
| `PySide6` (`ui.py`, `motion_ui.py`) | **SwiftUI** (Dark minimal UI) + `MTKView` / `Metal` layer preview |
| `Camera` + `macos_camera.mm` / `shared_camera.cpp` | **AVFoundation** (`AVCaptureSession`, `AVCaptureDevice.DiscoverySession`, `AVCaptureVideoDataOutput`) |
| `MediaPipe` Hand + Face + SelfieSegmenter | **Apple Vision** (`VNDetectHumanHandPoseRequest`, `VNDetectFaceLandmarksRequest`, `VNGeneratePersonSegmentationRequest`) làm engine tích hợp sẵn offline + **Adapter `MediaPipeTasksVision`** (`#if canImport(MediaPipeTasksVision)`) khi tích hợp SPM |
| Phát hiện chuyển động camera (desktop gần như tĩnh) | **CoreMotion** (`CMMotionManager` attitude/gyro/accel) + **Accelerate/Vision Optical Flow** (phát hiện tịnh tiến & zoom) + **ARKit 6DoF Pose** |
| Quét không gian & Panorama | **Panorama**: CoreMotion + `VNTranslationalImageRegistrationRequest` + kiểm chứng parallax + bản đồ cầu. **Spatial**: **ARKit** (`ARWorldTrackingConfiguration`, `ARMeshAnchor` khi có LiDAR, 2.5D keyframe projection khi không có LiDAR) |
| `OpenCV` xử lý ảnh & `InstantTransmission` | **Metal Compute/Render Shaders** + **Core Image** + **Accelerate (`vImage`)** trên `CVPixelBuffer` / `MTLTexture` |
| `VirtualCamera` / `WindowsCameraOutput` | Xử lý camera trực tiếp trong app + **AVAssetWriter** (xuất MP4 H.264), **Photos** (`PHPhotoLibrary`), **Share Sheet** |
| `sounddevice` + `soundfile` + Goku MP3 | **AVAudioEngine** + **AVAudioPlayerNode** tổng hợp âm thanh procedural nguyên bản (không dính bản quyền Goku MP3) + `fileImporter` chọn âm thanh cá nhân + `UIImpactFeedbackGenerator` |
| `QSettings` + `background_file.py` | `UserDefaults` + `FileManager` (Application Support PNG + JSON `BackgroundMetadata` ghi atomic) |

---

## 7. Các rủi ro về hiệu năng và bộ nhớ

1. **Áp lực `CVPixelBufferPool` & zero-copy**: Giữ quá nhiều `CMSampleBuffer`/`CVPixelBuffer` trên queue sẽ làm `AVCaptureVideoDataOutput` ngừng cấp frame mới. Giải pháp: single-slot atomic buffer exchange + sao chép tối thiểu hoặc render qua `CVMetalTextureCache`.
2. **Tranh chấp phần cứng giữa `AVCaptureSession` và `ARSession`**: Trên iOS, `AVCaptureSession` và `ARSession` không thể cùng chiếm camera sau đồng thời. Bắt buộc có bộ điều phối trạng thái (`CameraSessionCoordinator`) dừng phiên này trước khi mở phiên kia.
3. **3 model Vision cùng chạy ở 30 FPS**: Chạy `VNDetectHumanHandPoseRequest` + `VNDetectFaceLandmarksRequest` + `VNGeneratePersonSegmentationRequest` ở độ phân giải full trên CPU/ANE dễ gây nóng máy (`ProcessInfo.thermalState`). Giải pháp: downscale vùng inference (<= 640px ngang), chạy trên `visionQueue` riêng, hỗ trợ `AdaptiveQualityController` tự hạ độ phân giải / `segmentationEvery` khi nhiệt độ lên `.serious` / `.critical`.
4. **Tràn RAM ở Dynamic Background & Spatial Keyframes**:
   - Dynamic Background giữ giới hạn cứng `32 MiB` JPEG nén và tối đa `1280x720 @ 12 FPS` trong `5s`.
   - Spatial Scan giới hạn số keyframe lưu trữ (LRU angular-spatial budget, giới hạn kích thước mesh anchor buffer) và phản ứng ngay với `didReceiveMemoryWarningNotification`.
5. **Main Thread Freeze**: Tuyệt đối không chạy inference, nén JPEG, ghi `AVAssetWriter` hay xử lý Metal sync trên `@MainActor`.

---

## 8. Các khác biệt về camera giữa desktop và iPhone

1. **6DoF di động vs Webcam cố định**: iPhone bị cầm tay, xoay ngang/dọc, nghiêng, đi lại giữa các phòng, dẫn tới thay đổi phối cảnh và parallax 3D thực sự — một ảnh nền 2D duy nhất sẽ lập tức sai lệch và lộ người nếu không phát hiện chuyển động.
2. **Hệ tọa độ cảm biến vs UI Orientation**: Cảm biến camera iPhone gắn cố định theo hướng phần cứng (thường landscape), khác với hướng cầm máy (`Portrait`, `PortraitUpsideDown`, `LandscapeLeft`, `LandscapeRight`). Cần chuẩn hóa tất cả frame, mask, landmarks, background và pose về một hệ tọa độ chuẩn duy nhất (`CanonicalOrientation`).
3. **Mirroring**: Camera trước (`TrueDepth`) cần lật gương tự nhiên cho selfie, camera sau thì không; tọa độ normalized của Apple Vision có gốc ở **bottom-left** trong khi UIKit/Metal/OpenCV gốc ở **top-left**. Phải chuẩn hóa một lần duy nhất, tuyệt đối không lật kép.
4. **Đa ống kính & Zoom**: Camera sau có thể chuyển giữa `Ultra Wide (0.5x)`, `Wide (1x)`, `Telephoto (2x/3x/5x)` và thay đổi `videoZoomFactor` hoặc intrinsics. Thay đổi zoom/lens làm thay đổi FOV và phá vỡ nền Fixed đã chụp.
5. **Khả năng phần cứng không đồng nhất**: Chỉ một số dòng Pro có LiDAR (`ARMeshAnchor` + `sceneDepth`); camera trước không hỗ trợ `ARWorldTrackingConfiguration`.

---

## 9. Kế hoạch kiểm thử

1. **Unit Tests (Chạy độc lập thuật toán & state machine — `TeleportationCamTests`)**:
   - `GestureTests`: 9 kịch bản cử chỉ (đúng/sai, giữ 0.5s, hạ tay latch, mất tracking ngắn/dài, cooldown 1.2s, scale/dịch chuyển face landmarks, nghiêng đầu 25°-45°, thiếu mặt/che một phần tay).
   - `BackgroundTests`: 12+ kịch bản (chụp thành công, có người, dao động sáng, rung/nhiễu, xoay camera -> STALE, tịnh tiến -> STALE, đổi camera, đổi zoom, đổi orientation, từ chối nền stale, panorama thiếu góc & phát hiện parallax tịnh tiến, spatial mất tracking / ngoài vùng keyframe, dynamic loop 5s & cap 32 MiB).
   - `OrientationTests`: Portrait, PortraitUpsideDown, LandscapeLeft, LandscapeRight, Front mirrored (không double mirror), Back non-mirrored, chuyển camera an toàn, đồng bộ kích thước/tọa độ mask + landmarks + background.
   - `PrivacyTests`: Fail-closed nghiêm ngặt khi `HIDDEN` + `completeHide` hoặc `PrivacyLock` — mọi pixel output trùng khớp 100% background hợp lệ kể cả khi `mask = 0 / 0.5 / 1 / NaN`, và chuyển sang Neutral Lock Frame khi background thiếu, stale hoặc spatial confidence thấp.
   - `PerformanceTests`: Đo FPS EMA, latency, frame drop của single-slot buffer, giảm chất lượng thích nghi khi thermal `.serious`/`.critical` vẫn giữ nguyên Privacy Lock.
2. **UI Tests (`TeleportationCamUITests`)**: Kiểm tra luồng điều hướng 4 tab/màn hình, tương tác nút khóa ẩn, cài đặt, cảnh báo trạng thái.
3. **Host Static & Structural Verification (Windows)**: Kiểm tra toàn vẹn `project.pbxproj`, XML plist/scheme, cân bằng cú pháp Swift/Metal, không có nút giả/TODO, không thay đổi source desktop, không đóng gói file âm thanh bản quyền.
4. **Simulator & Physical Device Tests (macOS / iPhone — cần phần cứng Apple)**: Kiểm thử AVFoundation camera trước/sau, Vision trên Neural Engine, ARKit LiDAR (iPhone Pro) và non-LiDAR, đo FPS/CPU/GPU/RAM/Thermal 20 phút thực tế.

---

## 10. Những chức năng không thể bảo đảm trên tất cả thiết bị

1. **Camera ảo hệ thống cho cuộc gọi bên thứ ba (FaceTime, Zoom, Google Meet, Messenger)**: iOS không cung cấp public Camera Extension API cho ứng dụng bên thứ ba phát luồng video vào ứng dụng gọi video khác (chỉ macOS hỗ trợ CMIO Camera Extension). Vì vậy trên iOS, ứng dụng hoạt động độc lập trong app (Live Preview, xử lý thời gian thực, quay & xuất video MP4, lưu Photos, chia sẻ).
2. **Spatial 3D Mesh Reconstruction (LiDAR)**: Chỉ thiết bị có LiDAR Scanner hỗ trợ `ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)`. Thiết bị không có LiDAR dùng fallback 2.5D keyframe + 6DoF pose có giới hạn phạm vi tịnh tiến/parallax và tự động yêu cầu quét bổ sung hoặc fail-closed khi vượt giới hạn.
3. **Camera trước với ARKit World Tracking**: `ARWorldTrackingConfiguration` chỉ chạy trên camera sau; camera trước sử dụng `AVCaptureSession` + `CMMotionManager` + Optical Flow (`Fixed Mode` / `In-Place Scan` / `Panorama` giới hạn xoay tại chỗ).
4. **Portrait Upside Down trên iPhone Face ID**: Một số mẫu iPhone tai thỏ/Dynamic Island có thể bị UIKit hạn chế xoay ngược UI `portraitUpsideDown` ở mức hệ thống, dù lớp `OrientationNormalizer` vẫn hỗ trợ đầy đủ phép biến đổi toán học cho cả 4 hướng.
5. **Tốc độ 30 FPS ổn định với chế độ Accurate trên iPhone đời cũ**: Các máy chip cũ (A13 trở về trước) có thể cần `AdaptiveQualityController` tự hạ từ `720p @ 30fps` xuống inference width nhỏ hơn hoặc `segmentationEvery = 2..3` để tránh quá nhiệt.
