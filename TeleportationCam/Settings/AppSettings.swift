import Combine
import Foundation

/// Persisted application settings matching desktop `animecam/config.py` bounds,
/// adapted for iPhone dual-camera, haptics, adaptive performance, and procedural audio.
public final class AppSettings: ObservableObject, @unchecked Sendable {
    private let defaults: UserDefaults

    @Published public var enabled: Bool { didSet { save("enabled", enabled) } }
    @Published public var completeHide: Bool { didSet { save("completeHide", completeHide) } }
    @Published public var quickDisappear: Bool { didSet { save("quickDisappear", quickDisappear) } }
    @Published public var startHidden: Bool { didSet { save("startHidden", startHidden) } }
    @Published public var autoBackground: Bool { didSet { save("autoBackground", autoBackground) } }
    @Published public var adaptBackgroundLight: Bool { didSet { save("adaptBackgroundLight", adaptBackgroundLight) } }

    @Published public var gestureSensitivity: Double {
        didSet {
            let clamped = min(max(gestureSensitivity, 0.0), 1.0)
            if clamped != gestureSensitivity { gestureSensitivity = clamped; return }
            save("gestureSensitivity", clamped)
        }
    }
    @Published public var holdDuration: Double {
        didSet {
            let clamped = min(max(holdDuration, 0.25), 1.5)
            if clamped != holdDuration { holdDuration = clamped; return }
            save("holdDuration", clamped)
        }
    }
    @Published public var disappearDuration: Double {
        didSet {
            let clamped = min(max(disappearDuration, 0.3), 0.7)
            if clamped != disappearDuration { disappearDuration = clamped; return }
            save("disappearDuration", clamped)
        }
    }
    @Published public var appearDuration: Double {
        didSet {
            let clamped = min(max(appearDuration, 0.2), 1.5)
            if clamped != appearDuration { appearDuration = clamped; return }
            save("appearDuration", clamped)
        }
    }
    @Published public var glowIntensity: Double {
        didSet {
            let clamped = min(max(glowIntensity, 0.0), 1.5)
            if clamped != glowIntensity { glowIntensity = clamped; return }
            save("glowIntensity", clamped)
        }
    }
    @Published public var particleIntensity: Double {
        didSet {
            let clamped = min(max(particleIntensity, 0.0), 1.5)
            if clamped != particleIntensity { particleIntensity = clamped; return }
            save("particleIntensity", clamped)
        }
    }

    @Published public var defaultCamera: CameraPosition { didSet { save("defaultCamera", defaultCamera.rawValue) } }
    @Published public var mirrorFront: Bool { didSet { save("mirrorFront", mirrorFront) } }
    @Published public var mirrorBack: Bool { didSet { save("mirrorBack", mirrorBack) } }
    @Published public var processingQuality: ProcessingQuality { didSet { save("processingQuality", processingQuality.rawValue) } }
    @Published public var adaptiveQualityEnabled: Bool { didSet { save("adaptiveQualityEnabled", adaptiveQualityEnabled) } }
    @Published public var hapticFeedbackEnabled: Bool { didSet { save("hapticFeedbackEnabled", hapticFeedbackEnabled) } }
    @Published public var soundEnabled: Bool { didSet { save("soundEnabled", soundEnabled) } }
    @Published public var soundVolume: Double {
        didSet {
            let clamped = min(max(soundVolume, 0.0), 1.0)
            if clamped != soundVolume { soundVolume = clamped; return }
            save("soundVolume", clamped)
        }
    }
    @Published public var customSoundPath: String { didSet { save("customSoundPath", customSoundPath) } }
    @Published public var showDebugLandmarks: Bool { didSet { save("showDebugLandmarks", showDebugLandmarks) } }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let has = { (key: String) -> Bool in defaults.object(forKey: "tc.\(key)") != nil }

        self.enabled = has("enabled") ? defaults.bool(forKey: "tc.enabled") : true
        self.completeHide = has("completeHide") ? defaults.bool(forKey: "tc.completeHide") : true
        self.quickDisappear = has("quickDisappear") ? defaults.bool(forKey: "tc.quickDisappear") : true
        self.startHidden = has("startHidden") ? defaults.bool(forKey: "tc.startHidden") : false
        self.autoBackground = has("autoBackground") ? defaults.bool(forKey: "tc.autoBackground") : true
        self.adaptBackgroundLight = has("adaptBackgroundLight") ? defaults.bool(forKey: "tc.adaptBackgroundLight") : true

        self.gestureSensitivity = has("gestureSensitivity") ? min(max(defaults.double(forKey: "tc.gestureSensitivity"), 0), 1) : 0.5
        self.holdDuration = has("holdDuration") ? min(max(defaults.double(forKey: "tc.holdDuration"), 0.25), 1.5) : 0.5
        self.disappearDuration = has("disappearDuration") ? min(max(defaults.double(forKey: "tc.disappearDuration"), 0.3), 0.7) : 0.5
        self.appearDuration = has("appearDuration") ? min(max(defaults.double(forKey: "tc.appearDuration"), 0.2), 1.5) : 0.35
        self.glowIntensity = has("glowIntensity") ? min(max(defaults.double(forKey: "tc.glowIntensity"), 0), 1.5) : 0.7
        self.particleIntensity = has("particleIntensity") ? min(max(defaults.double(forKey: "tc.particleIntensity"), 0), 1.5) : 0.8

        let camRaw = defaults.string(forKey: "tc.defaultCamera") ?? CameraPosition.front.rawValue
        self.defaultCamera = CameraPosition(rawValue: camRaw) ?? .front
        self.mirrorFront = has("mirrorFront") ? defaults.bool(forKey: "tc.mirrorFront") : true
        self.mirrorBack = has("mirrorBack") ? defaults.bool(forKey: "tc.mirrorBack") : false
        let qRaw = has("processingQuality") ? defaults.integer(forKey: "tc.processingQuality") : ProcessingQuality.smooth.rawValue
        self.processingQuality = ProcessingQuality(rawValue: qRaw) ?? .smooth
        self.adaptiveQualityEnabled = has("adaptiveQualityEnabled") ? defaults.bool(forKey: "tc.adaptiveQualityEnabled") : true
        self.hapticFeedbackEnabled = has("hapticFeedbackEnabled") ? defaults.bool(forKey: "tc.hapticFeedbackEnabled") : true
        self.soundEnabled = has("soundEnabled") ? defaults.bool(forKey: "tc.soundEnabled") : true
        self.soundVolume = has("soundVolume") ? min(max(defaults.double(forKey: "tc.soundVolume"), 0), 1) : 0.35
        self.customSoundPath = defaults.string(forKey: "tc.customSoundPath") ?? ""
        self.showDebugLandmarks = has("showDebugLandmarks") ? defaults.bool(forKey: "tc.showDebugLandmarks") : false
    }

    public func resetDefaults() {
        enabled = true
        completeHide = true
        quickDisappear = true
        startHidden = false
        autoBackground = true
        adaptBackgroundLight = true
        gestureSensitivity = 0.5
        holdDuration = 0.5
        disappearDuration = 0.5
        appearDuration = 0.35
        glowIntensity = 0.7
        particleIntensity = 0.8
        defaultCamera = .front
        mirrorFront = true
        mirrorBack = false
        processingQuality = .smooth
        adaptiveQualityEnabled = true
        hapticFeedbackEnabled = true
        soundEnabled = true
        soundVolume = 0.35
        customSoundPath = ""
        showDebugLandmarks = false
    }

    private func save(_ key: String, _ value: Any) {
        defaults.set(value, forKey: "tc.\(key)")
    }
}