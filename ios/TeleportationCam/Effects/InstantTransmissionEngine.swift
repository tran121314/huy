import Foundation
import simd

public struct EffectParticleSeed: Sendable {
    public let angleFraction: Double
    public let distance: Double
    public let trailLength: Double
    public let sizeOffset: Double
}

public struct EffectRenderParameters: Equatable, Sendable {
    public let phase: TeleportState
    public let progress: Double
    public let visibility: Double
    public let contraction: Double
    public let scaleX: Double
    public let scaleY: Double
    public let shiftNormalizedX: Double
    public let glowStrength: Double
    public let particleIntensity: Double
    public let envelope: Double
    public let flash: Double
    public let useWholeFrameDissolve: Bool
}

/// Core 4-state Instant Transmission Engine preserving desktop `animecam/effects/instant.py`.
/// Supports VISIBLE -> DISAPPEARING -> HIDDEN -> APPEARING -> VISIBLE,
/// immediate `quickExit`, manual `hide` override (`forceComplete`), and 54 deterministic particle seeds.
public final class InstantTransmissionEngine: @unchecked Sendable {
    public private(set) var state: TeleportState = .visible
    public private(set) var startedAt: TimeInterval = 0
    public private(set) var forceComplete: Bool = false

    /// 54 fixed deterministic particle seeds matching desktop seed 42.
    public let particles: [EffectParticleSeed]

    private let lock = NSLock()

    public init() {
        var stateVal: UInt64 = 42
        func nextUnit() -> Double {
            // Deterministic SplitMix64 PRNG so particle layout never grows or allocates at runtime
            stateVal &+= 0x9E3779B97F4A7C15
            var z = stateVal
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z = z ^ (z >> 31)
            return Double(z & 0xFFFFFFFF) / Double(0x1_0000_0000)
        }
        self.particles = (0..<54).map { _ in
            EffectParticleSeed(
                angleFraction: nextUnit(),
                distance: nextUnit(),
                trailLength: nextUnit(),
                sizeOffset: nextUnit()
            )
        }
    }

    public func restore() {
        lock.lock()
        state = .visible
        forceComplete = false
        lock.unlock()
    }

    @discardableResult
    public func hide(backgroundReady: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard backgroundReady else { return false }
        state = .hidden
        forceComplete = true
        return true
    }

    @discardableResult
    public func trigger(now: TimeInterval, backgroundReady: Bool, quickExit: Bool = false) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard backgroundReady else { return false }
        switch state {
        case .visible:
            if quickExit {
                state = .hidden
                forceComplete = true
                startedAt = now
                return true
            }
            state = .disappearing
        case .hidden:
            state = .appearing
        case .disappearing, .appearing:
            return false
        }
        startedAt = now
        return true
    }

    @discardableResult
    public func advance(now: TimeInterval, disappearSeconds: TimeInterval, appearSeconds: TimeInterval) -> (phase: TeleportState, progress: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard state == .disappearing || state == .appearing else {
            return (state, 0.0)
        }
        let phase = state
        let duration = max(0.05, state == .disappearing ? disappearSeconds : appearSeconds)
        let progress = min(1.0, max(0.0, (now - startedAt) / duration))
        if progress >= 1.0 {
            state = (state == .disappearing) ? .hidden : .visible
        }
        return (phase, progress)
    }

    public func computeParameters(
        now: TimeInterval,
        enabled: Bool,
        backgroundReady: Bool,
        disappearSeconds: Double,
        appearSeconds: Double,
        completeHide: Bool,
        glow: Double,
        particleIntensity: Double
    ) -> EffectRenderParameters {
        lock.lock()
        if !enabled || !backgroundReady {
            state = .visible
            forceComplete = false
            lock.unlock()
            return EffectRenderParameters(
                phase: .visible, progress: 0, visibility: 1, contraction: 0,
                scaleX: 1, scaleY: 1, shiftNormalizedX: 0,
                glowStrength: 0, particleIntensity: 0, envelope: 0, flash: 0,
                useWholeFrameDissolve: false
            )
        }
        let phase = state
        lock.unlock()

        let (_, p) = advance(now: now, disappearSeconds: disappearSeconds, appearSeconds: appearSeconds)

        lock.lock()
        let currentState = state
        let effectiveComplete = completeHide || forceComplete
        if currentState == .visible {
            forceComplete = false
        }
        lock.unlock()

        if currentState == .visible {
            return EffectRenderParameters(
                phase: .visible, progress: 0, visibility: 1, contraction: 0,
                scaleX: 1, scaleY: 1, shiftNormalizedX: 0,
                glowStrength: 0, particleIntensity: 0, envelope: 0, flash: 0,
                useWholeFrameDissolve: false
            )
        }

        if currentState == .hidden {
            return EffectRenderParameters(
                phase: .hidden, progress: 1, visibility: 0, contraction: 1,
                scaleX: 0.35, scaleY: 0.88, shiftNormalizedX: 0.13,
                glowStrength: 0, particleIntensity: 0, envelope: 0, flash: 0,
                useWholeFrameDissolve: effectiveComplete
            )
        }

        let eased = p * p * (3.0 - 2.0 * p)
        let visibility = (phase == .disappearing) ? (1.0 - eased) : eased
        let contraction = (phase == .disappearing) ? (1.0 - visibility) : 0.0
        let sx = 1.0 - 0.65 * contraction
        let sy = 1.0 - 0.12 * contraction
        let shiftNorm = 0.13 * contraction * (phase == .disappearing ? 1.0 : -1.0)
        let envelope = pow(max(0.0, sin(.pi * p)), 0.7)
        let flash = exp(-pow((p - 0.45) / 0.16, 2.0))
        let glowScale = (phase == .appearing) ? 0.4 : 1.0

        return EffectRenderParameters(
            phase: phase,
            progress: p,
            visibility: visibility,
            contraction: contraction,
            scaleX: sx,
            scaleY: sy,
            shiftNormalizedX: shiftNorm,
            glowStrength: glow * glowScale,
            particleIntensity: particleIntensity,
            envelope: envelope,
            flash: flash,
            useWholeFrameDissolve: (phase == .appearing && effectiveComplete)
        )
    }
}
