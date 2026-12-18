import AVFoundation
import Foundation

/// Takes AVSpeechSynthesizer's delegate calls so the service can stay on the
/// main actor.
private final class SpeechDelegateProxy: NSObject, AVSpeechSynthesizerDelegate {
    var onIdle: (() -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onIdle?()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        onIdle?()
    }
}

/// Speaks warnings and directions over whatever the driver is listening to.
///
/// The audio session is the fiddly part. Music is ducked rather than stopped,
/// a podcast pauses for the sentence and resumes, the voice goes out over
/// Bluetooth or the car's speakers like any other playback, and the session is
/// handed back after each sentence so the music comes back up.
@MainActor
final class SpeechService {
    var volume: Float = 1.0

    private let synthesizer = AVSpeechSynthesizer()
    private let proxy = SpeechDelegateProxy()
    private var sessionActive = false
    private var releaseTask: Task<Void, Never>?
    private var chimePlayer: AVAudioPlayer?
    private let voice = SpeechService.bestVoice()

    init() {
        synthesizer.delegate = proxy
        proxy.onIdle = { [weak self] in
            Task { @MainActor in self?.scheduleRelease() }
        }
        try? AVAudioSession.sharedInstance().setCategory(
            .playback,
            mode: .voicePrompt,
            options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers]
        )
    }

    /// Speak a sentence. An urgent one cuts off whatever is being said.
    func speak(_ text: String, urgent: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        activate()
        if urgent, synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .word)
        }
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = voice
        // A little quicker than default: a warning that takes three seconds
        // at 100 km/h has cost you eighty metres.
        utterance.rate = min(AVSpeechUtteranceDefaultSpeechRate * 1.06, AVSpeechUtteranceMaximumSpeechRate)
        utterance.volume = volume
        utterance.postUtteranceDelay = 0.05
        synthesizer.speak(utterance)
    }

    /// A short two-note tone, for warnings that should not be a sentence.
    /// Played through the same session as speech, so it reaches the car.
    func chime() {
        activate()
        if chimePlayer == nil {
            chimePlayer = try? AVAudioPlayer(data: Self.chimeWav, fileTypeHint: AVFileType.wav.rawValue)
            chimePlayer?.prepareToPlay()
        }
        chimePlayer?.volume = volume
        chimePlayer?.currentTime = 0
        chimePlayer?.play()
        scheduleRelease(after: 1.0)
    }

    func stopAll() {
        synthesizer.stopSpeaking(at: .immediate)
        chimePlayer?.stop()
        scheduleRelease(after: 0)
    }

    private func activate() {
        releaseTask?.cancel()
        releaseTask = nil
        guard !sessionActive else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        sessionActive = true
    }

    /// Hand the session back once nothing is playing, so the music un-ducks.
    private func scheduleRelease(after seconds: Double = 0.4) {
        releaseTask?.cancel()
        releaseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            if self.synthesizer.isSpeaking || self.chimePlayer?.isPlaying == true { return }
            guard self.sessionActive else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            self.sessionActive = false
        }
    }

    /// The best Australian voice installed. Enhanced and premium voices are
    /// free downloads in Settings, Accessibility, Spoken Content.
    private static func bestVoice() -> AVSpeechSynthesisVoice? {
        let australian = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "en-AU" }
        if let best = australian.max(by: { $0.quality.rawValue < $1.quality.rawValue }) {
            return best
        }
        return AVSpeechSynthesisVoice(language: "en-AU") ?? AVSpeechSynthesisVoice(language: "en-GB")
    }

    /// Two short sine notes as a WAV file, built once in memory so the app
    /// ships no sound files.
    private static let chimeWav: Data = {
        let sampleRate = 44_100
        let notes: [(frequency: Double, seconds: Double)] = [(988, 0.11), (1_319, 0.17)]
        var samples: [Int16] = []
        for note in notes {
            let count = Int(Double(sampleRate) * note.seconds)
            for i in 0..<count {
                let t = Double(i) / Double(sampleRate)
                let attack = min(1, Double(i) / (Double(sampleRate) * 0.005))
                let release = min(1, Double(count - i) / (Double(sampleRate) * 0.05))
                let value = sin(2 * Double.pi * note.frequency * t) * attack * release * 0.6
                samples.append(Int16(value * Double(Int16.max)))
            }
        }

        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func put(_ text: String) {
            data.append(contentsOf: Array(text.utf8))
        }
        let byteCount = samples.count * 2
        put("RIFF")
        put(UInt32(36 + byteCount))
        put("WAVE")
        put("fmt ")
        put(UInt32(16))
        put(UInt16(1))
        put(UInt16(1))
        put(UInt32(sampleRate))
        put(UInt32(sampleRate * 2))
        put(UInt16(2))
        put(UInt16(16))
        put("data")
        put(UInt32(byteCount))
        for sample in samples { put(sample) }
        return data
    }()
}
