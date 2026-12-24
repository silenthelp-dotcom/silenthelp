import AVFoundation

private final class SpeakerDelegate: NSObject, AVSpeechSynthesizerDelegate {
    func release(_ s: AVSpeechSynthesizer) {
        guard !s.isSpeaking else { return }   // a newer utterance is already playing
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { release(s) }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { release(s) }
}

/// Speaks bot replies. Nothing is recorded or saved.
@MainActor
final class Speaker {
    private let synth = AVSpeechSynthesizer()
    private let delegate = SpeakerDelegate()

    init() { synth.delegate = delegate }

    var isSpeaking: Bool { synth.isSpeaking }

    func speak(_ text: String) {
        stop()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "en-US")
        synth.speak(u)
    }

    func stop() {
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
    }
}
