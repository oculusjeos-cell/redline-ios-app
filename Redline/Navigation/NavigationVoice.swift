@preconcurrency import AVFoundation
import Foundation

/// Speaks guidance lines. Everything that touches speech runs on its own queue, never the main thread:
/// `AVSpeechSynthesizer.speak` waits for the speech service, and while that service loads a voice or is busy
/// the wait can last many seconds (seen on CI after Resume: the whole app froze for over 30 s). The map and
/// the keys must never wait for the voice.
@MainActor
final class NavigationVoice {
    private let speaker = Speaker()
    /// A line is queued or being read. Kept here so a new line is turned away at once, as before.
    private var speaking = false
    private var line = 0
    /// True when a line starts, false once it is over. Drive mode's music makes room for it.
    var onSpeaking: ((Bool) -> Void)?

    @discardableResult
    func speak(_ text: String) -> Bool {
        guard !text.isEmpty, !speaking else { return false }
        speaking = true
        line += 1
        let id = line
        onSpeaking?(true)
        speaker.say(text) { [weak self] in
            Task { @MainActor in
                guard let self, self.line == id else { return }
                self.speaking = false
                self.onSpeaking?(false)
            }
        }
        return true
    }

    func stop() {
        line += 1
        if speaking { onSpeaking?(false) }
        speaking = false
        speaker.stop()
    }
}

/// Owns the synthesizer and the audio session, on one serial queue.
private final class Speaker: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "redline.voice", qos: .userInitiated)
    private var synthesizer: AVSpeechSynthesizer?
    private var current: AVSpeechUtterance?
    private var finished: (@Sendable () -> Void)?

    func say(_ text: String, finished: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            if synthesizer == nil {
                let made = AVSpeechSynthesizer()
                made.delegate = self
                made.usesApplicationAudioSession = true
                synthesizer = made
            }
            guard let synthesizer, !synthesizer.isSpeaking else { return finished() }
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(.playback, mode: .voicePrompt,
                                        options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
                try session.setActive(true)
            } catch { return finished() }
            let utterance = VoiceChoice.utterance(for: text)
            current = utterance
            self.finished = finished
            synthesizer.speak(utterance)
        }
    }

    func stop() {
        queue.async { [self] in
            if synthesizer?.isSpeaking == true { synthesizer?.stopSpeaking(at: .immediate) }
            end(current)
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        queue.async { [self] in end(utterance) }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        queue.async { [self] in end(utterance) }
    }

    /// On the queue: the line is over, so the audio session lets other audio back up.
    private func end(_ utterance: AVSpeechUtterance?) {
        guard let utterance, current === utterance else { return }
        current = nil
        let done = finished
        finished = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        done?()
    }
}

/// Which voice reads the guidance, and how a line is written out so it sounds like a person said it.
/// By default the most natural voice installed for the phone's language wins: Premium, then Enhanced, then the
/// standard voice, never a novelty voice. The driver can pick another in Settings, including their own Personal
/// Voice once they allow it. A chosen voice that is gone (deleted, or another iPhone's) falls back to the best.
enum VoiceChoice {
    /// The chosen voice's identifier. Empty or missing means the best available.
    static let key = "navigation.voice.identifier"

    static var chosenIdentifier: String? {
        let value = UserDefaults.standard.string(forKey: key) ?? ""
        return value.isEmpty ? nil : value
    }

    /// The voice guidance uses now.
    static func voice() -> AVSpeechSynthesisVoice? {
        if let id = chosenIdentifier, let chosen = AVSpeechSynthesisVoice(identifier: id) { return chosen }
        return best()
    }

    static func utterance(for text: String, voice: AVSpeechSynthesisVoice? = voice()) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: spoken(text))
        utterance.voice = voice
        // A touch quicker than the default reads as calm and natural with the better voices, never rushed.
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.04
        utterance.pitchMultiplier = 1
        utterance.prefersAssistiveTechnologySettings = false
        return utterance
    }

    /// The voices a driver can choose from for this language, most natural first.
    static func choices(language: String = AVSpeechSynthesisVoice.currentLanguageCode()) -> [AVSpeechSynthesisVoice] {
        let base = language.split(separator: "-").first.map(String.init) ?? language
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(base) && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { rank($0, language: language) > rank($1, language: language) }
    }

    /// The most natural installed voice for the phone's language. Personal Voice is never picked on its own.
    static func best(language: String = AVSpeechSynthesisVoice.currentLanguageCode()) -> AVSpeechSynthesisVoice? {
        choices(language: language).first { !$0.voiceTraits.contains(.isPersonalVoice) }
            ?? AVSpeechSynthesisVoice(language: language)
    }

    static func qualityName(_ voice: AVSpeechSynthesisVoice) -> String {
        if voice.voiceTraits.contains(.isPersonalVoice) { return "Personal Voice" }
        switch voice.quality {
        case .premium: return "Premium"
        case .enhanced: return "Enhanced"
        default: return "Standard"
        }
    }

    /// Quality first, then the phone's own region, then the voices that sound most natural reading directions.
    private static func rank(_ voice: AVSpeechSynthesisVoice, language: String) -> Int {
        var score = 0
        switch voice.quality {
        case .premium: score += 300
        case .enhanced: score += 200
        default: score += 100
        }
        if voice.voiceTraits.contains(.isPersonalVoice) { score -= 50 }
        if voice.language == language { score += 20 }
        let name = voice.name.lowercased()
        if let index = preferred.firstIndex(where: { name.hasPrefix($0) }) { score += 10 - min(index, 9) }
        return score
    }

    /// Clear, warm voices that read directions well, best first.
    private static let preferred = ["ava", "zoe", "evan", "nathan", "noelle", "joelle", "allison", "samantha", "tom", "susan"]

    // MARK: Writing a line out

    /// Spells out what a voice would otherwise read letter by letter: "N Main St" is "North Main Street",
    /// "St Louis" stays "Saint Louis", "Dr" before a name is "Doctor".
    static func spoken(_ text: String) -> String {
        let words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var out: [String] = []
        for (index, word) in words.enumerated() {
            let next = index + 1 < words.count ? words[index + 1] : nil
            out.append(expand(word, next: next))
        }
        return out.joined(separator: " ")
    }

    private static func expand(_ word: String, next: String?) -> String {
        // Keep trailing punctuation where it was.
        let core = word.trimmingCharacters(in: CharacterSet(charactersIn: ",.;:"))
        guard !core.isEmpty, let range = word.range(of: core) else { return word }
        let tail = String(word[range.upperBound...])
        let beforeName = next.map { $0.first?.isUppercase == true } ?? false
        let replacement: String?
        switch core {
        case "St": replacement = beforeName ? "Saint" : "Street"
        case "Dr": replacement = beforeName ? "Doctor" : "Drive"
        case "Ave", "Av": replacement = "Avenue"
        case "Rd": replacement = "Road"
        case "Blvd": replacement = "Boulevard"
        case "Hwy": replacement = "Highway"
        case "Fwy": replacement = "Freeway"
        case "Expy": replacement = "Expressway"
        case "Pkwy": replacement = "Parkway"
        case "Ln": replacement = "Lane"
        case "Ct": replacement = "Court"
        case "Cir": replacement = "Circle"
        case "Pl": replacement = "Place"
        case "Trl": replacement = "Trail"
        case "Ter": replacement = "Terrace"
        case "Sq": replacement = "Square"
        case "Mt": replacement = "Mount"
        case "Ft": replacement = "Fort"
        case "Jr": replacement = "Junior"
        case "N": replacement = "North"
        case "S": replacement = "South"
        case "E": replacement = "East"
        case "W": replacement = "West"
        case "NE": replacement = "Northeast"
        case "NW": replacement = "Northwest"
        case "SE": replacement = "Southeast"
        case "SW": replacement = "Southwest"
        default: replacement = nil
        }
        if let replacement { return replacement + tail }
        // "US-75" and "I-35": the route letters, then the number, as a driver says them.
        if core.hasPrefix("US-"), core.dropFirst(3).first?.isNumber == true { return "U.S. " + core.dropFirst(3) + tail }
        if core.hasPrefix("I-"), core.dropFirst(2).first?.isNumber == true { return "I " + core.dropFirst(2) + tail }
        return word
    }
}
