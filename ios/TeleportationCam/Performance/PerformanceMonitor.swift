import Foundation
#if os(iOS)
import UIKit
#endif
import Darwin

/// Tracks FPS (EMA), inference duration, end-to-end latency, dropped frames,
/// physical RAM footprint (`task_vm_info`), and iOS thermal state.
public final class PerformanceMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var previousFinish: TimeInterval?
    private var fpsEMA: Double = 0
    private var lastInferenceMs: Double = 0
    private var lastLatencyMs: Double = 0
    private var droppedFramesTotal: Int = 0
    private var memoryWarningCount: Int = 0
    private var lastMemoryWarningTime: TimeInterval = 0

    public var currentThermalState: ProcessInfo.ThermalState {
        ProcessInfo.processInfo.thermalState
    }

    public init() {
        #if os(iOS)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.recordMemoryWarning(at: ProcessInfo.processInfo.systemUptime)
        }
        #endif
    }

    public func recordMemoryWarning(at timestamp: TimeInterval) {
        lock.lock()
        memoryWarningCount += 1
        lastMemoryWarningTime = timestamp
        lock.unlock()
    }

    public func hasRecentMemoryPressure(now: TimeInterval, windowSeconds: TimeInterval = 15.0) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return memoryWarningCount > 0 && (now - lastMemoryWarningTime) <= windowSeconds
    }

    public func recordFrame(
        finishedAt: TimeInterval,
        capturedAt: TimeInterval,
        inferenceMs: Double,
        droppedInSlot: Int
    ) {
        lock.lock()
        if let prev = previousFinish, finishedAt > prev {
            let instantFPS = 1.0 / max(finishedAt - prev, 1e-6)
            fpsEMA = fpsEMA == 0 ? instantFPS : (0.90 * fpsEMA + 0.10 * instantFPS)
        }
        previousFinish = finishedAt
        lastInferenceMs = inferenceMs
        lastLatencyMs = max(0, (finishedAt - capturedAt) * 1000.0)
        droppedFramesTotal += max(0, droppedInSlot)
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        previousFinish = nil
        fpsEMA = 0
        lastInferenceMs = 0
        lastLatencyMs = 0
        droppedFramesTotal = 0
        lock.unlock()
    }

    public func snapshot(activeInferenceWidth: Int, effectiveSegmentationEvery: Int) -> PipelineMetrics {
        lock.lock()
        let metrics = PipelineMetrics(
            fps: fpsEMA,
            inferenceMs: lastInferenceMs,
            latencyMs: lastLatencyMs,
            droppedFrames: droppedFramesTotal,
            memoryMB: Self.residentMemoryMB(),
            thermalLevel: Self.thermalLabel(currentThermalState),
            activeInferenceWidth: activeInferenceWidth,
            effectiveSegmentationEvery: effectiveSegmentationEvery
        )
        lock.unlock()
        return metrics
    }

    public static func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Bình thường"
        case .fair: return "Hơi ấm"
        case .serious: return "Nóng — Tự giảm tải"
        case .critical: return "Quá nhiệt — Tiết kiệm tối đa"
        @unknown default: return "Không rõ"
        }
    }

    public static func residentMemoryMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }
}