# Báo cáo Kiểm thử — Teleportation Cam Native iOS

## Phân loại phạm vi kiểm thử

| Hạng mục | Trạng thái trên Windows Host | Trạng thái cần thực thi trên macOS / iPhone |
| --- | --- | --- |
| **Static & Structural Verification** (`verify_ios_project.py`) | **ĐÃ CHẠY & ĐẠT** | N/A |
| **Unit Tests (`TeleportationCamTests`)** | Đã triển khai đầy đủ 5 bộ test (21 test cases); chưa thể biên dịch Swift trên Windows | Chạy qua `xcodebuild test` trên macOS |
| **UI Tests (`TeleportationCamUITests`)** | Đã triển khai; chưa thể chạy XCUITest trên Windows | Chạy trên iOS Simulator / iPhone |
| **Physical Device Tests (LiDAR & Non-LiDAR)** | Chưa có thiết bị Apple kết nối | Cần kiểm thử trực tiếp trên iPhone thật (Front TrueDepth, Back Wide, ARKit LiDAR & non-LiDAR) |

## Danh sách Test Suites đã triển khai

1. `TeleportationCamTests/GestureTests.swift`:
   - `testValidGestureNormalizedAcrossResolutions`
   - `testWrongGestureOpenPalmDistantHandAndMissingFace`
   - `testHeadRollTiltAcceptsRotatedForehead`
   - `testHoldCooldownReleaseLatchAndTrackingLoss`
   - `testShortOcclusionPreservesHoldAndStallNeverCredits`
2. `TeleportationCamTests/BackgroundTests.swift`:
   - `testFixedCaptureSucceedsWhenEmptyAndRejectsPerson`
   - `testMovementDetectorCatchesRotationTranslationShakeZoomAndSwitch`
   - `testPanoramaRejectsTranslationParallaxAndMissingSectors`
   - `testSpatialTrackingLossAndNonLiDARBounds`
   - `testDynamicLoopMemoryCapAndSeamPosition`
3. `TeleportationCamTests/OrientationTests.swift`:
   - `testAllFourOrientationsCanonicalDimensionsAndRoundTripPoints`
   - `testFrontMirroredVsBackNonMirroredSingleMirrorOnly`
   - `testBackgroundTransformAndMaskAlignment`
   - `testCrossCameraBackgroundIncompatibleAfterCameraSwitch`
4. `TeleportationCamTests/PrivacyTests.swift`:
   - `testCompleteHideNeverLeaksLivePixelsEvenWhenMaskFailsOrNaN`
   - `testFailClosedOutputsNeutralLockFrameWhenBackgroundMissingStaleOrSpatialLost`
5. `TeleportationCamTests/PerformanceTests.swift`:
   - `testLatestFrameSlotDropsOldFramesWithoutUnboundedQueue`
   - `testPerformanceMonitorFPSEMAAndLatency`
   - `testAdaptiveQualityScalesDownUnderThermalAndMemoryPressureWithoutBreakingPrivacy`
6. `TeleportationCamUITests/TeleportationCamUITests.swift`:
   - `testMainTabsAndPrimaryControlsExist`