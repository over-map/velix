import AVFoundation
import Observation
import CoreHaptics
@preconcurrency import FerrostarCore
import Foundation
import UIKit

/// The voice control in MapControlStack (P5): All → Alerts only → Mute.
enum VoiceMode: String, CaseIterable, Sendable {
    case all, alerts, mute

    var next: VoiceMode {
        switch self {
        case .all: .alerts
        case .alerts: .mute
        case .mute: .all
        }
    }
    /// Turn-by-turn instructions are spoken.
    var speaksTurns: Bool { self == .all }
    /// Hazard alerts are spoken (the haptic fires in every mode).
    var speaksHazards: Bool { self != .mute }
}

/// One speech synthesizer for Ferrostar's turn instructions and the app's hazard prompts, so they queue rather than
/// talk over each other, and an audio session the app owns: keeps speaking with the screen locked (UIBackgroundModes
/// audio) and ducks music only while a prompt is spoken. Filippo, 20 Dec: active for the whole ride, the session kept
/// Spotify quiet from start to arrival, even muted.
@MainActor
@Observable
final class RideVoice {
    @ObservationIgnored let synthesizer = AVSpeechSynthesizer()
    /// Handed to FerrostarCore; muted outside `VoiceMode.all`.
    @ObservationIgnored let turns: SpokenInstructionObserver
    private(set) var mode: VoiceMode = .all
    /// Every utterance as it starts, finishes or is cancelled, and audio session errors (the ride log, M7 review).
    @ObservationIgnored var onEvent: (_ phase: String, _ text: String) -> Void = { _, _ in } {
        didSet { listener.onEvent = onEvent }
    }
    @ObservationIgnored private let listener = SpeechListener()

    /// Whether the session is active, i.e. other audio is ducked.
    @ObservationIgnored private(set) var ducking = false
    @ObservationIgnored private var release: Task<Void, Never>?

    init() {
        turns = SpokenInstructionObserver(synthesizer: synthesizer, isMuted: false, managesAudioSession: false)
        synthesizer.delegate = listener      // Ferrostar's observer leaves the delegate free
        listener.onSpeaking = { [weak self] speaking in
            MainActor.assumeIsolated { speaking ? self?.duck() : self?.releaseSoon() }
        }
    }

    /// Sets the category only: the session goes active (ducking other audio) when an utterance starts, and inactive
    /// again once the synthesizer has nothing left to say.
    func start() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .voicePrompt,
                                                            options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        } catch {
            onEvent("error", "audio session: \(error.localizedDescription)")
        }
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        release?.cancel()
        unduck()
    }

    private func duck() {
        release?.cancel()
        guard !ducking else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            ducking = true
        } catch {
            onEvent("error", "audio session: \(error.localizedDescription)")
        }
    }

    /// After a short pause, so a queued instruction right after a hazard alert doesn't bring the music up between them
    /// (and the synthesizer's audio has stopped: deactivating with audio still running fails).
    private func releaseSoon() {
        release?.cancel()
        release = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled, !self.synthesizer.isSpeaking else { return }
            self.unduck()
        }
    }

    private func unduck() {
        guard ducking else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ducking = false
        } catch {
            onEvent("error", "audio session release: \(error.localizedDescription)")
        }
    }

    func set(_ mode: VoiceMode) {
        self.mode = mode
        onEvent("mode", mode.rawValue)
        if turns.isMuted == mode.speaksTurns { turns.toggleMute() }   // Ferrostar only offers a toggle
        if mode == .mute { synthesizer.stopSpeaking(at: .word) }
    }

    func cycle() { set(mode.next) }

    /// A hazard alert (≤ 6 words, P5 `HZ`): spoken next, ahead of any queued turn instruction.
    func speakHazard(_ text: String) {
        guard mode.speaksHazards else { return }
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .word) }
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "en-GB")
        u.prefersAssistiveTechnologySettings = true
        synthesizer.speak(u)
    }
}

/// Reports the synthesizer's utterances (its delegate calls come on the main thread).
private final class SpeechListener: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    var onEvent: (String, String) -> Void = { _, _ in }
    /// true as an utterance starts, false as one finishes or is cancelled.
    var onSpeaking: (Bool) -> Void = { _ in }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        onSpeaking(true)
        onEvent("started", u.speechString)
    }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        onEvent("finished", u.speechString)
        onSpeaking(false)
    }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        onEvent("cancelled", u.speechString)
        onSpeaking(false)
    }
}

/// Two short taps when a hazard is close (P5 S4e; HANDOFF open question 5: tune on a handlebar mount).
@MainActor
final class RideHaptics {
    private var engine: CHHapticEngine?

    init() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        engine = try? CHHapticEngine()
        engine?.isAutoShutdownEnabled = true
    }

    func hazard() {
        guard let engine, let pattern = try? Self.twoTaps() else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return
        }
        try? engine.start()
        try? engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
    }

    static func twoTaps() throws -> CHHapticPattern {
        let tap = { (t: TimeInterval) in
            CHHapticEvent(eventType: .hapticTransient, parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.7),
            ], relativeTime: t)
        }
        return try CHHapticPattern(events: [tap(0), tap(0.18)], parameters: [])
    }
}
