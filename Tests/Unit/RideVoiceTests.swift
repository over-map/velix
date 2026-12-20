import Testing
@testable import Velix

/// Filippo, 20 Dec: Spotify stayed quiet for the whole ride, even with the voice muted. Other audio is ducked only
/// while a prompt is spoken.
@MainActor
struct RideVoiceTests {
    @Test func startingARideDoesNotDuckOtherAudio() {
        let voice = RideVoice()
        voice.start()
        #expect(!voice.ducking)
        voice.stop()
    }

    @Test func mutedHazardsNeverDuck() {
        let voice = RideVoice()
        voice.start()
        voice.set(.mute)
        voice.speakHazard("Tram rails ahead")
        #expect(!voice.ducking)
        #expect(!voice.synthesizer.isSpeaking)
        voice.stop()
    }
}
