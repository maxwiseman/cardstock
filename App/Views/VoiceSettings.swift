import AVFAudio
import CardKit
import SwiftUI
import VoiceKit

/// Voices are a preference of this user on this device. Decks can give us
/// language hints, but never force a particular voice or pace on a listener.
@MainActor @Observable
final class SpeechPreferences {
    static let shared = SpeechPreferences()
    private let storage = UserDefaults.standard
    var speed: Double {
        didSet { storage.set(speed, forKey: "speechSpeed") }
    }
    var selections: [String: String] {
        didSet { storage.set(selections, forKey: "speakingVoices") }
    }
    private(set) var installed = NeuralSpeech.shared.installed
    private(set) var hasFiles = NeuralSpeech.shared.hasFiles
    private(set) var installing: VoicePack?
    private(set) var removing = false
    private(set) var installationIssue: String?
    private var download: Task<Void, Never>?

    func install(_ pack: VoicePack) {
        guard installing == nil && !removing else { return }
        installationIssue = nil
        installing = pack
        download = Task {
            defer {
                installed = NeuralSpeech.shared.installed
                hasFiles = NeuralSpeech.shared.hasFiles
                installing = nil
                download = nil
            }
            do {
                try await NeuralSpeech.shared.install(pack)
                try Task.checkCancellation()
                selections[pack.rawValue] = pack.primary.id
            } catch {
                if !Task.isCancelled {
                    installationIssue =
                        "Couldn’t prepare the voices. Check your connection and available storage, then try again."
                }
            }
        }
    }

    func cancelDownload() {
        download?.cancel()
    }

    func remove() {
        guard installing == nil && !removing else { return }
        installationIssue = nil
        removing = true
        SpeechPlayer.shared.stop()
        Task {
            defer { removing = false }
            do {
                try await NeuralSpeech.shared.removeDownloads()
                installed = []
                hasFiles = false
                selections = selections.filter { NeuralVoice.selected($0.value, language: $0.key) == nil }
            } catch {
                installationIssue = "The downloaded Cardstock voices couldn’t be removed. Please try again."
                installed = NeuralSpeech.shared.installed
                hasFiles = NeuralSpeech.shared.hasFiles
            }
        }
    }

    private init() {
        speed = storage.object(forKey: "speechSpeed") as? Double ?? 0.95
        selections = storage.dictionary(forKey: "speakingVoices") as? [String: String] ?? [:]
    }
}

struct VoiceSettings: View {
    @Environment(\.scenePhase) private var phase
    @State private var voices = [AVSpeechSynthesisVoice]()
    @State private var language = Pronunciation.baseLanguage(AVSpeechSynthesisVoice.currentLanguageCode())
    @State private var sample = ""
    @State private var previewID = UUID()
    @State private var issue: String?
    @State private var confirmRemoval = false
    @Bindable private var preferences = SpeechPreferences.shared
    private let player = SpeechPlayer.shared

    private var languages: [String] {
        Set(voices.map { Pronunciation.baseLanguage($0.language) }).sorted {
            Pronunciation.languageName($0).localizedStandardCompare(Pronunciation.languageName($1)) == .orderedAscending
        }
    }
    private var choices: [AVSpeechSynthesisVoice] {
        voices.filter { Pronunciation.baseLanguage($0.language) == language }
    }
    private var automatic: AVSpeechSynthesisVoice? { Pronunciation.bestVoice(for: language, from: choices) }
    private var pack: VoicePack? {
        #if arch(arm64)
            VoicePack(rawValue: language)
        #else
            nil
        #endif
    }
    private var neuralChoices: [NeuralVoice] {
        guard let pack, preferences.installed.contains(pack) else { return [] }
        return pack.voices
    }
    private var selected: Binding<String> {
        Binding(
            get: {
                guard let id = preferences.selections[language],
                    choices.contains(where: { $0.identifier == id }) || neuralChoices.contains(where: { $0.id == id })
                else { return "" }
                return id
            },
            set: { id in
                player.stop(owner: previewID)
                issue = nil
                preferences.selections[language] = id.isEmpty ? nil : id
            })
    }

    var body: some View {
        Group {
            Section {
                Picker("Language", selection: $language) {
                    ForEach(languages, id: \.self) { code in
                        Text(Pronunciation.languageName(code)).tag(code)
                    }
                }
                Picker("Voice", selection: selected) {
                    Text("Automatic").tag("")
                    if !neuralChoices.isEmpty {
                        Divider()
                        ForEach(neuralChoices) { voice in Text("\(voice.name) · Kokoro").tag(voice.id) }
                    }
                    Divider()
                    ForEach(choices, id: \.identifier) { voice in
                        Text(name(voice)).tag(voice.identifier)
                    }
                }
                .disabled(preferences.installing == pack && pack != nil || preferences.removing)
                if selected.wrappedValue.isEmpty, let automatic {
                    Text("Automatic uses \(name(automatic)) for this preview.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Text("Speed")
                    Slider(value: $preferences.speed, in: 0.65...1.3, step: 0.05)
                        .accessibilityLabel("Speaking speed")
                    Text(preferences.speed.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit().frame(minWidth: 45)
                }
            } header: {
                Text("Pronunciation")
            } footer: {
                Text("Choose a voice for each language. Your choices apply to every deck on this device.")
            }
            Section("Preview") {
                TextField("Enter a word or phrase", text: $sample, axis: .vertical)
                    .lineLimit(1...3).textFieldStyle(.plain)
                let active = player.active == previewID
                HStack {
                    Button(active ? "Stop" : "Play Sample", systemImage: active ? "stop.fill" : "play.fill") {
                        if active { player.stop(owner: previewID) } else { preview() }
                    }
                    .disabled(sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || preferences.removing)
                    if active, let name = player.voiceName {
                        Spacer()
                        if player.preparing { ProgressView().controlSize(.small) }
                        Text(name).foregroundStyle(.secondary)
                    }
                }
                if let issue { Text(issue).foregroundStyle(.secondary) }
            }
            voiceDownloads
        }
        .alert("Remove all downloaded Cardstock voices?", isPresented: $confirmRemoval) {
            Button("Remove", role: .destructive) { preferences.remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "All languages share one speech model. Cardstock will use an Apple voice for any language that used a downloaded voice."
            )
        }
        .onAppear { reload() }
        .onChange(of: phase) { if phase == .active { reload() } }
        .onChange(of: language, initial: true) {
            player.stop(owner: previewID)
            issue = nil
            sample = Self.samples[language] ?? Pronunciation.languageName(language)
        }
        .onDisappear { player.stop(owner: previewID) }
    }

    private var voiceDownloads: some View {
        Section {
            if let current = preferences.installing {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Preparing \(Pronunciation.languageName(current.rawValue)) voices…")
                    Spacer()
                    Button("Cancel") { preferences.cancelDownload() }
                }
            } else if let pack, neuralChoices.isEmpty {
                Button("Download & Use \(pack.primary.name)", systemImage: "arrow.down.circle") {
                    player.stop(owner: previewID)
                    issue = nil
                    preferences.install(pack)
                }
                .disabled(preferences.removing)
                let names = pack.voices.map(\.name).formatted(.list(type: .and))
                let size = pack.estimatedMegabytes(sharingModel: !preferences.installed.isEmpty)
                Text(
                    "\(names) · About \(size) MB on this device. Download once from Hugging Face. Speech runs offline."
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if preferences.hasFiles && preferences.installing == nil {
                Button("Remove Downloaded Voices…", role: .destructive) { confirmRemoval = true }
                    .disabled(preferences.removing)
            }
            if let message = preferences.installationIssue {
                Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            if pack != nil || preferences.hasFiles || preferences.installing != nil { Text("Kokoro Voices") }
        } footer: {
            Text(
                "Automatic prefers Premium and Enhanced Apple voices. Add Apple voices in Accessibility → Read & Speak."
            )
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func name(_ voice: AVSpeechSynthesisVoice) -> String {
        let region = Locale(identifier: voice.language).region?.identifier ?? voice.language
        let quality: String =
            switch voice.quality {
            case .premium: " · Premium"
            case .enhanced: " · Enhanced"
            default: ""
            }
        let name = voice.name.replacingOccurrences(of: " (Premium)", with: "")
            .replacingOccurrences(of: " (Enhanced)", with: "")
        return "\(name) (\(region))\(quality)"
    }

    private func reload() {
        voices = Pronunciation.voices
        if !languages.contains(language), let first = languages.first { language = first }
    }

    private func preview() {
        do {
            issue = nil
            let utterance = try Pronunciation.utterance(
                sample, language: language,
                preferences: preferences.selections, speed: preferences.speed)
            player.play(utterance, owner: previewID) { issue = $0 }
        } catch { issue = error.localizedDescription }
    }

    private static let samples = [
        "en": "A light-year is the distance light travels in one year.",
        "fr": "Bonjour, je voudrais une tasse de thé, s’il vous plaît.",
        "es": "Buenos días. Me gustaría una taza de té, por favor.",
        "de": "Guten Morgen. Ich hätte gerne eine Tasse Tee.",
        "it": "Buongiorno, vorrei una tazza di tè, per favore.",
        "pt": "Bom dia, gostaria de uma xícara de chá, por favor.",
        "ja": "おはようございます。お茶を一杯お願いします。",
        "zh": "早上好，请给我一杯茶。",
        "ko": "안녕하세요. 차 한 잔 주세요.",
        "nl": "Goedemorgen, ik wil graag een kopje thee.",
        "ru": "Доброе утро. Чашку чая, пожалуйста.",
        "ar": "صباح الخير، أريد كوبًا من الشاي من فضلك.",
        "hi": "नमस्ते, मुझे एक कप चाय चाहिए।",
    ]
}
