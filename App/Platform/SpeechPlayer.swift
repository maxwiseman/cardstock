import AVFAudio
import CardKit
import SwiftUI
import VoiceKit

/// Own playback across both editors and study sheets, so switching
/// cards or pressing another speaker never queues a second reading.
@MainActor @Observable
final class SpeechPlayer: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    static let shared = SpeechPlayer()
    private let synth = AVSpeechSynthesizer()
    private(set) var active: UUID?
    private(set) var preparing = false
    private(set) var voiceName: String?
    private var current: ObjectIdentifier?
    private var rendering: Task<Void, Never>?
    private var audio: AVAudioPlayer?

    override init() {
        super.init()
        synth.delegate = self
    }

    func play(_ utterance: AVSpeechUtterance, owner: UUID, previewError: ((String) -> Void)? = nil) {
        stop()
        active = owner
        let language = Pronunciation.baseLanguage(utterance.voice?.language ?? "")
        let id = SpeechPreferences.shared.selections[language]
        guard let voice = NeuralVoice.selected(id, language: language) else {
            playApple(utterance)
            return
        }

        preparing = true
        voiceName = voice.name
        rendering = Task {
            do {
                let data = try await NeuralSpeech.shared.render(
                    utterance.speechString, voice: voice,
                    speed: utterance.rate / AVSpeechUtteranceDefaultSpeechRate)
                try Task.checkCancellation()
                let speaker = try AVAudioPlayer(data: data)
                speaker.delegate = self
                current = ObjectIdentifier(speaker)
                audio = speaker
                guard speaker.play() else { throw LibraryError("Couldn’t start playback.") }
                preparing = false
            } catch {
                guard !Task.isCancelled else { return }
                if let previewError {
                    stop()
                    previewError("Couldn’t play \(voice.name). Try a shorter phrase or reinstall the voice pack.")
                } else {
                    // A failed local model must not interrupt a study session.
                    audio = nil
                    playApple(utterance)
                }
            }
        }
    }

    private func playApple(_ utterance: AVSpeechUtterance) {
        preparing = false
        voiceName = utterance.voice?.name
        current = ObjectIdentifier(utterance)
        synth.speak(utterance)
    }

    func stop(owner: UUID? = nil) {
        guard let active, owner == nil || active == owner else { return }
        self.active = nil
        current = nil
        rendering?.cancel()
        rendering = nil
        preparing = false
        voiceName = nil
        audio?.stop()
        audio = nil
        synth.stopSpeaking(at: .immediate)
    }

    nonisolated private func ended(_ source: AnyObject) {
        let key = ObjectIdentifier(source)
        Task { @MainActor in
            if self.current == key {
                self.active = nil
                self.current = nil
                self.audio = nil
                self.voiceName = nil
                self.rendering = nil
            }
        }
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        ended(player)
    }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        ended(player)
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        ended(utterance)
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        ended(utterance)
    }
}

struct SpeakButton: View {
    let text: String
    let side: String
    let language: String?
    var examples: [String] = []
    var studyCardID: String?
    private let player = SpeechPlayer.shared
    @State private var id = UUID()
    @State private var error: String?
    #if os(macOS)
        private let hit: CGFloat = 28
    #else
        private let hit: CGFloat = 44
    #endif

    var body: some View {
        let canSpeak = !Pronunciation.spokenText(text).isEmpty
        // Replacing a study toolbar item on every reveal replays the glass
        // insertion animation. Keep its identity, even for image-only sides.
        if canSpeak || studyCardID != nil {
            playbackButton
                .disabled(!canSpeak)
                .onDisappear { player.stop(owner: id) }
                .onChange(of: text) { player.stop(owner: id) }
                .onChange(of: side) { player.stop(owner: id) }
                .onChange(of: studyCardID) { player.stop(owner: id) }
                .alert(
                    "Can’t Speak This Card",
                    isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
                ) {
                    Button("OK") {}
                } message: {
                    Text(error ?? "")
                }
        }
    }

    private var playbackButton: some View {
        let playing = player.active == id
        let label: String = playing ? "Stop speaking" : "Speak \(side)"
        return Button {
            if playing { player.stop(owner: id) } else { play(slow: false) }
        } label: {
            Group {
                if playing && player.preparing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: playing ? "stop.fill" : "speaker.wave.2.fill")
                        .font(.body.weight(.medium))
                }
            }.frame(width: hit, height: hit).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(playing ? "Stop speaking" : "Speak \(side) · Choose Speak Slowly from the context menu")
        .accessibilityLabel(label)
        .accessibilityValue(playing ? (player.voiceName ?? "") : "")
        .accessibilityAction(named: "Speak Slowly") { play(slow: true) }
        .contextMenu {
            Button("Speak Slowly", systemImage: "tortoise") { play(slow: true) }
            if playing { Button("Stop Speaking", systemImage: "stop.fill") { player.stop(owner: id) } }
        }
    }

    private func play(slow: Bool) {
        do {
            let settings = SpeechPreferences.shared
            let utterance = try Pronunciation.utterance(
                text, language: language, examples: examples, slow: slow,
                preferences: settings.selections, speed: settings.speed)
            player.play(utterance, owner: id)
        } catch { self.error = error.localizedDescription }
    }
}

struct SpeechOptions: View {
    @Binding var draft: Deck
    @State private var expanded = false
    @State private var languages: [String] = []

    var body: some View {
        DisclosureGroup("Card Languages", isExpanded: $expanded) {
            language("Front", value: $draft.frontLanguage)
            language("Back", value: $draft.backLanguage)
            Text("Set a language for short words that are hard to detect. Choose voices in Settings → Pronunciation.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: expanded) { if expanded { languages = Pronunciation.languages } }
    }

    private func language(_ title: String, value: Binding<String?>) -> some View {
        Picker(title, selection: value) {
            Text("Automatic").tag(String?.none)
            if let saved = value.wrappedValue, !languages.contains(saved) {
                Text(Pronunciation.languageName(saved)).tag(Optional(saved))
            }
            Divider()
            ForEach(languages, id: \.self) { code in
                Text(Pronunciation.languageName(code)).tag(Optional(code))
            }
        }
    }
}
