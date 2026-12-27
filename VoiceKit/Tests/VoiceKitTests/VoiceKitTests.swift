import Foundation
import Testing

@testable import VoiceKit

@Test func voiceSelectionStaysInItsLanguage() {
    for pack in VoicePack.allCases {
        #expect(pack.voices.contains(pack.primary))
        for voice in pack.voices {
            #expect(NeuralVoice.selected(voice.id, language: pack.rawValue) == voice)
        }
    }
    #expect(NeuralVoice.selected(NeuralVoice.heart.id, language: "es") == nil)
    #expect(NeuralVoice.selected("com.apple.voice.premium.en-US.Ava", language: "en") == nil)
    #expect(NeuralVoice.selected("kokoro.unknown", language: "en") == nil)
}

@Test func missingVoiceDoesNotDownload() async throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let store = NeuralSpeech(root: url)
    await #expect(throws: NeuralSpeech.SpeechError.unavailable) {
        try await store.render("Bonjour", voice: .siwis, speed: 1)
    }
    #expect(!store.hasFiles)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CARDSTOCK_TEST_NEURAL"] == "1"))
func installAndReadOffline() async throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let store = NeuralSpeech(root: url)
    for pack in VoicePack.allCases {
        try await store.install(pack)
        #expect(store.installed.contains(pack))
    }
    // Use a fresh instance so none of the installer’s in-memory engines or
    // downloaded voice arrays can mask a failure to load without a network.
    let offline = NeuralSpeech(root: url)
    for voice in NeuralVoice.allCases {
        let text =
            switch voice.pack {
            case .english: "A light-year is the distance light travels in one year."
            case .french: "Bonjour, je voudrais une tasse de thé, s’il vous plaît."
            case .spanish: "Buenos días. Me gustaría una taza de té, por favor."
            }
        let data = try await offline.render(text, voice: voice, speed: 0.95)
        #expect(data.prefix(4) == Data("RIFF".utf8))
        #expect(data.count > 48_044 && data.count < 480_044)
        #expect(data.dropFirst(44).contains(where: { $0 > 2 && $0 < 250 }))
        print("Offline \(voice.name) WAV: \(data.count) bytes")
    }
    let word = try await offline.render("Inertia.", voice: .heart, speed: 1)
    let slow = try await offline.render("Inertia.", voice: .heart, speed: 0.7)
    #expect(slow.count > word.count)
    try await offline.removeDownloads()
    #expect(!offline.hasFiles)
    #expect(offline.installed.isEmpty)
    await #expect(throws: NeuralSpeech.SpeechError.unavailable) {
        try await offline.render("Inertia.", voice: .heart, speed: 1)
    }
}
