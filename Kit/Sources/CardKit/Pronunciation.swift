import AVFAudio
import Foundation
import NaturalLanguage

public enum Pronunciation {
    /// Do not pronounce TeX commands or cloze placeholders as literal words.
    public static func spokenText(_ input: String) -> String {
        let text = MathMarkup(input).runs.compactMap { run -> String? in
            if case .text(let words) = run { return words }
            return nil
        }.joined(separator: " ").replacingOccurrences(of: "[…]", with: "…").clean
        return text.contains { $0.isLetter || $0.isNumber } ? text : ""
    }

    public static func detectedLanguage(_ text: String, examples: [String] = []) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(512)))
        // A single word is often ambiguous. Prefer context from this side of
        // other cards in the same deck when it is available.
        if text.split(whereSeparator: \.isWhitespace).count < 4 {
            for sample in examples.prefix(12) where sample != text {
                recognizer.processString(spokenText(String(sample.prefix(180))))
            }
        }
        guard let match = recognizer.languageHypotheses(withMaximum: 3).max(by: { $0.value < $1.value }),
            match.value >= 0.52, match.key != .undetermined
        else { return nil }
        return match.key.rawValue
    }

    @MainActor public static var voices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter {
            $0.identifier.hasPrefix("com.apple.") && !$0.voiceTraits.contains(.isPersonalVoice)
                && !$0.identifier.contains(".speech.synthesis.voice.") && !$0.identifier.contains(".eloquence.")
        }.sorted {
            if $0.quality != $1.quality { return $0.quality.rawValue > $1.quality.rawValue }
            let small = $0.identifier.contains("super-compact")
            if small != $1.identifier.contains("super-compact") { return !small }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }.reduce(into: [AVSpeechSynthesisVoice]()) { list, voice in
            if !list.contains(where: { $0.language == voice.language && $0.name == voice.name }) { list.append(voice) }
        }
    }

    @MainActor public static var languages: [String] {
        Array(Set(voices.map(\.language))).sorted {
            languageName($0).localizedStandardCompare(languageName($1)) == .orderedAscending
        }
    }

    public static func languageName(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }

    public static func baseLanguage(_ code: String) -> String {
        String(code.split(separator: "-").first ?? "").lowercased()
    }

    @MainActor public static func bestVoice(for requested: String, from installed: [AVSpeechSynthesisVoice])
        -> AVSpeechSynthesisVoice?
    {
        let primary = baseLanguage(requested)
        let matches = installed.filter { baseLanguage($0.language) == primary }
        let local = AVSpeechSynthesisVoice(language: requested)?.language
        return matches.first { $0.language == requested } ?? matches.first { $0.language == local } ?? matches.first
    }

    @MainActor public static func utterance(
        _ input: String, language: String?, examples: [String] = [], slow: Bool = false,
        preferences: [String: String] = [:], speed: Double = 1
    ) throws -> AVSpeechUtterance {
        let text = spokenText(input)
        guard !text.isEmpty else { throw LibraryError("There’s no text to pronounce on this side.") }
        let preferred =
            language ?? detectedLanguage(text, examples: examples) ?? AVSpeechSynthesisVoice.currentLanguageCode()
        let installed = voices
        let key = baseLanguage(preferred)
        let override = installed.first { $0.identifier == preferences[key] && baseLanguage($0.language) == key }
        guard let voice = override ?? bestVoice(for: preferred, from: installed) else {
            throw LibraryError(
                "No \(languageName(preferred)) voice is available. Download a voice in Accessibility settings or choose a language in Edit Deck."
            )
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * (slow ? 0.75 : 1) * Float(min(1.3, max(0.65, speed)))
        return utterance
    }
}
