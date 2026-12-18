import Foundation

public struct GestureStatus: Equatable, Sendable {
    public let triggered: Bool
    public let progress: Double
    public let score: Double
    public let label: String
}

/// Independent, UI-decoupled Gesture State Machine matching `animecam/tracking.py` `GestureGate`:
/// - Configurable hold duration (default 0.5s)
/// - Cooldown (default 1.2s)
/// - Release latch requiring hand lowered before next trigger (default 0.25s with score < 0.35)
/// - Occlusion grace (default 0.16s) without counting missing/stalled frames toward hold or release
/// - Exponential moving average + hysteresis (enter 0.68, sustain 0.48)
public final class GestureStateMachine: @unchecked Sendable {
    public var holdDuration: TimeInterval
    public var cooldownDuration: TimeInterval
    public var graceDuration: TimeInterval
    public var releaseDuration: TimeInterval

    private let lock = NSLock()
    private var lastTime: TimeInterval?
    private var lastKnownTime: TimeInterval?
    private var filteredScore: Double = 0.0
    private var isActive: Bool = false
    private var heldDuration: TimeInterval = 0.0
    private var isLatched: Bool = false
    private var releasedDuration: TimeInterval = 0.0
    private var nextAllowedTime: TimeInterval = 0.0
    private var previousKnown: Bool = false

    public init(
        holdDuration: TimeInterval = 0.5,
        cooldownDuration: TimeInterval = 1.2,
        graceDuration: TimeInterval = 0.16,
        releaseDuration: TimeInterval = 0.25
    ) {
        self.holdDuration = holdDuration
        self.cooldownDuration = cooldownDuration
        self.graceDuration = graceDuration
        self.releaseDuration = releaseDuration
    }

    public func reset() {
        lock.lock()
        lastTime = nil
        lastKnownTime = nil
        filteredScore = 0.0
        isActive = false
        heldDuration = 0.0
        isLatched = false
        releasedDuration = 0.0
        nextAllowedTime = 0.0
        previousKnown = false
        lock.unlock()
    }

    public func requireRelease() {
        lock.lock()
        isLatched = true
        heldDuration = 0.0
        releasedDuration = 0.0
        lock.unlock()
    }

    public func update(score: Double?, now: TimeInterval) -> GestureStatus {
        lock.lock()
        defer { lock.unlock() }

        let dt = lastTime == nil ? 0.0 : max(0.0, now - lastTime!)
        lastTime = now

        guard let score else {
            releasedDuration = 0.0
            previousKnown = false
            if lastKnownTime == nil || (now - lastKnownTime!) > graceDuration {
                isActive = false
                heldDuration = 0.0
                filteredScore = 0.0
            }
            return GestureStatus(
                triggered: false,
                progress: min(heldDuration / max(holdDuration, 0.05), 1.0),
                score: filteredScore,
                label: "Tạm mất nhận diện"
            )
        }

        // Never credit unobserved time or a stalled pipeline toward hold or release.
        let credit = (previousKnown && dt <= graceDuration) ? min(dt, 0.10) : 0.0
        if dt > graceDuration {
            heldDuration = 0.0
            releasedDuration = 0.0
        }
        previousKnown = true
        lastKnownTime = now

        let alpha = dt > 0 ? (1.0 - exp(-min(dt, 0.2) / 0.07)) : 1.0
        filteredScore += alpha * (score - filteredScore)

        if isLatched {
            releasedDuration = score < 0.35 ? (releasedDuration + credit) : 0.0
            if releasedDuration >= releaseDuration {
                isLatched = false
                heldDuration = 0.0
                isActive = false
            }
            return GestureStatus(
                triggered: false,
                progress: 0.0,
                score: filteredScore,
                label: "Hạ tay trước khi thực hiện lại"
            )
        }

        if now < nextAllowedTime {
            return GestureStatus(
                triggered: false,
                progress: 0.0,
                score: filteredScore,
                label: "Chờ trước lần tiếp theo"
            )
        }

        isActive = filteredScore >= (isActive ? 0.48 : 0.68)
        heldDuration = (isActive && score >= 0.48) ? (heldDuration + credit) : 0.0

        if heldDuration >= holdDuration {
            isLatched = true
            releasedDuration = 0.0
            heldDuration = 0.0
            nextAllowedTime = now + cooldownDuration
            return GestureStatus(
                triggered: true,
                progress: 1.0,
                score: filteredScore,
                label: "Đã nhận cử chỉ"
            )
        }

        return GestureStatus(
            triggered: false,
            progress: min(heldDuration / max(holdDuration, 0.05), 1.0),
            score: filteredScore,
            label: isActive ? "Giữ tay ổn định" : "Sẵn sàng"
        )
    }
}
