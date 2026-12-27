import AVFAudio
import Foundation
import Testing

@testable import CardKit

@Test func languageSettingsAndSpokenText() throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = try Library(url: folder.appending(path: "test.sqlite"))
    var deck = Deck(name: "French")
    let old = try JSONEncoder().encode(deck)
    #expect(try JSONDecoder().decode(Deck.self, from: old).frontLanguage == nil)
    deck.frontLanguage = "fr-FR"
    deck.backLanguage = "en-US"
    try library.save(deck)
    #expect(try library.deck(deck.id).frontLanguage == "fr-FR")
    #expect(try library.deck(deck.id).backLanguage == "en-US")
    deck.frontLanguage = "Invalid language!"
    #expect(throws: LibraryError.self) { try library.save(deck) }
    #expect(Pronunciation.spokenText(#"Velocity \(v\)"#) == "Velocity")
    #expect(Pronunciation.spokenText(#"\[F = ma\]"#).isEmpty)
    #expect(Pronunciation.spokenText("À bientôt !") == "À bientôt !")
}

@MainActor private final class Samples {
    var audibleFrames = 0
    var complete = false

    // Buffer callbacks arrive off the main thread. Only the count moves
    // between threads and we never store or play the synthesized sound.

    nonisolated func analyze(_ buffer: AVAudioBuffer) {
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }
        let count = Int(pcm.frameLength)
        let audible: Bool
        if let floats = pcm.floatChannelData?.pointee {
            audible = (0..<count).contains { abs(floats[$0]) > 0.002 }
        } else if let ints = pcm.int16ChannelData?.pointee {
            audible = (0..<count).contains { abs(Int(ints[$0])) > 65 }
        } else {
            audible = false
        }
        Task { @MainActor in
            if audible { self.audibleFrames += count }
            if count <= 1 { self.complete = true }
        }
    }
}

@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["CARDSTOCK_TEST_VOICES"] == "1"))
func renderedSpeech() async throws {
    let synth = AVSpeechSynthesizer()
    for (language, text) in [
        ("fr-FR", "Bonjour, je voudrais une tasse de thé, s’il vous plaît."),
        ("en-US", "Good morning, I would like a cup of tea, please."),
        ("es-ES", "Buenos días, me gustaría una taza de té, por favor."),
    ] {
        let code = Pronunciation.detectedLanguage(text)
        #expect(code == String(language.prefix(2)))
        let available = Pronunciation.voices.filter { $0.language == language }
        let utterance = try Pronunciation.utterance(text, language: language)
        print(
            "Before rendering \(language): \(available.map(\.name)) selected \(utterance.voice?.identifier ?? "none")")
        #expect(utterance.voice?.quality.rawValue == available.map(\.quality.rawValue).max())
        if let other = available.last {
            let withOverride = try Pronunciation.utterance(
                text, language: language,
                preferences: [
                    Pronunciation.baseLanguage(language): other.identifier
                ])
            #expect(withOverride.voice?.identifier == other.identifier)
        }
        let slower = try Pronunciation.utterance(text, language: language, slow: true)
        #expect(slower.rate < utterance.rate)
        #expect(utterance.voice?.language == language)
        let samples = Samples()
        synth.write(utterance) { @Sendable buffer in samples.analyze(buffer) }
        for _ in 0..<150 {
            if samples.complete { break }
            try await Task.sleep(for: .milliseconds(80))
        }
        print(
            "Voice test \(language) recognized \(code ?? "unknown") rendered \(samples.audibleFrames) frames on \(utterance.voice?.name ?? "none")"
        )
        #expect(samples.audibleFrames > 5000)
        synth.stopSpeaking(at: .immediate)
    }
}
