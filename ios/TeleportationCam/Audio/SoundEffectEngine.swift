import AVFoundation
import Foundation
#if os(iOS)
import UIKit
#endif

/// License-clean procedural Instant Transmission audio synthesizer using AVAudioEngine,
/// plus validated user-selected custom audio playback (< 8 MB, <= 10s).
/// Does NOT bundle any copyrighted Goku audio recording.
public final class SoundEffectEngine: @unchecked Sendable {
    public enum SoundError: LocalizedError {
        case fileTooLarge
        case invalidDuration
        case unreadableAudio

        public var errorDescription: String? {
            switch self {
            case .fileTooLarge: return "Tệp âm thanh phải nhỏ hơn 8 MB."
            case .invalidDuration: return "Âm thanh phải dài hơn 0 và không quá 10 giây."
            case .unreadableAudio: return "Không đọc được định dạng tệp âm thanh."
            }
        }
    }

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let queue = DispatchQueue(label: "com.teleportationcam.audio", qos: .userInitiated)
    private var proceduralBuffer: AVAudioPCMBuffer?
    private var isSetup = false

    public init() {
        setupEngine()
    }

    deinit {
        engine.stop()
    }

    public func playReturnCue(volume: Double, customPath: String, hapticsEnabled: Bool) {
        if hapticsEnabled {
            triggerHaptic(style: .medium)
        }
        guard volume > 0.001 else { return }
        let clampedVol = Float(min(max(volume, 0.0), 1.0))

        queue.async { [weak self] in
            guard let self else { return }
            self.ensureRunning()
            self.playerNode.volume = clampedVol

            if !customPath.isEmpty, let customBuffer = try? self.loadCustomAudioBuffer(url: URL(fileURLWithPath: customPath)) {
                self.playerNode.stop()
                self.playerNode.scheduleBuffer(customBuffer, at: nil, options: .interrupts, completionHandler: nil)
                self.playerNode.play()
                return
            }

            if let buffer = self.proceduralBuffer {
                self.playerNode.stop()
                self.playerNode.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
                self.playerNode.play()
            }
        }
    }

    public func validateAndImportAudio(from sourceURL: URL, destinationDirectory: URL) throws -> URL {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let attrs = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        if size <= 0 || size > 8_000_000 {
            throw SoundError.fileTooLarge
        }

        let file = try AVAudioFile(forReading: sourceURL)
        let duration = Double(file.length) / max(file.fileFormat.sampleRate, 1.0)
        if duration <= 0.0 || duration > 10.0 {
            throw SoundError.invalidDuration
        }

        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let target = destinationDirectory.appendingPathComponent("custom-teleport-cue.\(sourceURL.pathExtension.isEmpty ? "m4a" : sourceURL.pathExtension)")
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
        try FileManager.default.copyItem(at: sourceURL, to: target)
        return target
    }

    public func triggerHaptic(style: HapticKind) {
        #if os(iOS)
        DispatchQueue.main.async {
            switch style {
            case .light:
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            case .medium:
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            case .success:
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .warning:
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
        }
        #endif
    }

    public enum HapticKind: Sendable {
        case light, medium, success, warning
    }

    private func setupEngine() {
        let sampleRate: Double = 44_100
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        engine.attach(playerNode)
        engine.connect(playerNode, to: engine.mainMixerNode, format: format)
        proceduralBuffer = synthesizeProceduralCue(format: format, durationSeconds: 0.46)
        isSetup = true
    }

    private func ensureRunning() {
        guard isSetup else { return }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        if !engine.isRunning {
            try? engine.start()
        }
    }

    private func loadCustomAudioBuffer(url: URL) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        let frameCount = AVAudioFrameCount(min(file.length, AVAudioFramePosition(file.fileFormat.sampleRate * 10.0)))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount) else {
            throw SoundError.unreadableAudio
        }
        try file.read(into: buffer, frameCount: frameCount)
        return buffer
    }

    /// Generates an original sci-fi phase-teleport shimmer + transient snap (MIT-clean procedural audio).
    private func synthesizeProceduralCue(format: AVAudioFormat, durationSeconds: Double) -> AVAudioPCMBuffer? {
        let sampleRate = format.sampleRate
        let frameCount = AVAudioFrameCount(sampleRate * durationSeconds)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return nil }
        buffer.frameLength = frameCount
        guard let left = buffer.floatChannelData?[0], let right = buffer.floatChannelData?[1] else { return nil }

        var phaseA = 0.0
        var phaseB = 0.0
        var phaseC = 0.0
        for i in 0..<Int(frameCount) {
            let t = Double(i) / sampleRate
            let u = t / durationSeconds
            // Crisp attack + exponential shimmer decay
            let env = min(1.0, t / 0.008) * exp(-4.8 * u)
            // Rising phase-shift harmonic sweep (740 Hz -> 2380 Hz) + FM bell shimmer
            let freqA = 740.0 + 1640.0 * pow(u, 0.55)
            let freqB = freqA * 1.498
            let fmMod = sin(2.0 * .pi * 42.0 * t) * 140.0 * (1.0 - u)
            phaseA += 2.0 * .pi * (freqA + fmMod) / sampleRate
            phaseB += 2.0 * .pi * freqB / sampleRate
            phaseC += 2.0 * .pi * 310.0 / sampleRate

            let transient = exp(-t * 85.0) * sin(phaseC) * 0.35
            let signal = (0.55 * sin(phaseA) + 0.30 * sin(phaseB) + transient) * env * 0.72
            let stereoTilt = 0.08 * sin(2.0 * .pi * 7.0 * t)
            left[i] = Float(signal * (1.0 - stereoTilt))
            right[i] = Float(signal * (1.0 + stereoTilt))
        }
        return buffer
    }
}