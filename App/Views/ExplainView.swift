import CardKit
import SwiftUI

/// A private rehearsal, separate from the graded modes. Dismissal discards
/// the draft and feedback, including any recognized speech.
struct ExplainView: View {
    let card: Flashcard
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var draft = ""
    @State private var dictation = LocalDictation()
    @State private var report: Explanation?
    @State private var checked = Set<Int>()
    @State private var checking: Task<Void, Never>?
    @State private var canUseModel = false
    @FocusState private var editing: Bool

    #if os(iOS)
        private let hitArea: CGFloat = 44
    #else
        private let hitArea: CGFloat = 30
    #endif

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    dismiss()
                } label: {
                    Label("Close", systemImage: "xmark").labelStyle(.iconOnly)
                        .frame(width: hitArea, height: hitArea).contentShape(Rectangle())
                }
                .buttonStyle(.plain).keyboardShortcut(.cancelAction)
                Spacer()
                Text("Explain It Back").font(.headline)
                Spacer()
                Color.clear.frame(width: hitArea, height: hitArea)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            Divider()
            Form {
                Section("Question") { face(answer: false) }
                if let report { feedback(report) } else { entry }
            }
            .formStyle(.grouped)
            .scrollDismissesKeyboard(.interactively)
            Divider()
            HStack {
                if report != nil {
                    Button("Try Again") {
                        draft = ""
                        checked.removeAll()
                        report = nil
                        editing = true
                    }
                    Spacer()
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                } else if checking != nil {
                    ProgressView().controlSize(.small)
                    Text("Checking on device…").foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                    Button("Self-check") { check(allowModel: false) }
                } else {
                    dictationButton
                    Spacer()
                    Button(canUseModel ? "Check Points" : "Self-check") { check(allowModel: canUseModel) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            dictation.state != .idle || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(16)
        }
        .onAppear { canUseModel = Explanation.supportsModel(card) }
        .onDisappear {
            dictation.cancel()
            checking?.cancel()
        }
        .onChange(of: phase) {
            if phase == .active { canUseModel = Explanation.supportsModel(card) }
            if phase == .background || (phase == .inactive && dictation.state == .listening) {
                dictation.cancel()
            }
        }
        #if os(macOS)
            .frame(width: 570, height: 570)
        #endif
    }

    @ViewBuilder private func face(answer: Bool) -> some View {
        let text = answer ? card.back : card.front
        let image = (answer ? card.backImage : card.frontImage).flatMap { try? model.library.media($0) }
        let audio = (answer ? card.backAudio : card.frontAudio).flatMap { try? model.library.media($0) }
        if !text.isEmpty {
            MathText(text, size: 18)
                .font(answer ? .body : .headline).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let mask = card.occlusion, let image {
            MaskedPicture(data: image, mask: mask, revealed: answer)
        }
        if audio != nil || (image != nil && card.occlusion == nil) {
            AttachmentView(image: card.occlusion == nil ? image : nil, audio: audio)
                .disabled(dictation.state != .idle)
        }
    }

    private var entry: some View {
        Section {
            TextEditor(text: $draft)
                .focused($editing)
                .accessibilityLabel("Your explanation")
                .frame(minHeight: 116)
                .disabled(dictation.state != .idle || checking != nil)
                .overlay(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text(dictation.state == .listening ? "Listening…" : "Explain the answer in your own words.")
                            .foregroundStyle(.tertiary).padding(6)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            if dictation.installing {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Getting on-device dictation…").foregroundStyle(.secondary)
                }
            }
            if let message = dictation.message {
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if dictation.canDownload {
                Button("Get Dictation", systemImage: "arrow.down.circle") { dictation.install() }
            }
        } header: {
            Text("Your explanation")
        } footer: {
            Text(
                "Your words stay on this device and are discarded when you close. This exercise doesn’t change your scores."
            )
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var dictationButton: some View {
        switch dictation.state {
        case .idle:
            Button("Dictate", systemImage: "mic") {
                editing = false
                SpeechPlayer.shared.stop()
                let code = model.summary(card.deckID)?.deck.backLanguage
                let locale = code.map { Locale(identifier: $0) } ?? .current
                let prefix = draft.isEmpty ? "" : draft + " "
                dictation.start(locale: locale) { words in draft = prefix + words }
            }
            .disabled(dictation.installing)
            .help("Dictate for up to 90 seconds using an installed on-device language.")
        case .preparing:
            ProgressView().controlSize(.small)
            Button("Cancel") { dictation.cancel() }
        case .listening:
            Button("Stop", systemImage: "stop.circle.fill") { dictation.stop() }
                .foregroundStyle(.red)
        case .finishing:
            ProgressView().controlSize(.small)
            Text("Finishing…").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func feedback(_ report: Explanation) -> some View {
        Section {
            Text(report.message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !report.checklist.isEmpty {
                Text("Select the points you covered.").font(.callout)
                ForEach(report.checklist.indices, id: \.self) { index in
                    Button {
                        if !checked.insert(index).inserted { checked.remove(index) }
                    } label: {
                        Label(
                            report.checklist[index],
                            systemImage: checked.contains(index) ? "checkmark.circle.fill" : "circle"
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .multilineTextAlignment(.leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(checked.contains(index) ? .isSelected : [])
                }
            }
            points(report.covered, title: "Covered", symbol: "checkmark.circle.fill", color: .green)
            points(report.revisit, title: "Revisit", symbol: "arrow.counterclockwise.circle.fill", color: .orange)
        } header: {
            Text(report.source.rawValue)
        }
        Section("Your explanation") {
            Text(verbatim: draft).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        Section("Reference answer") { face(answer: true) }
    }

    @ViewBuilder private func points(_ phrases: [String], title: String, symbol: String, color: Color) -> some View {
        if !phrases.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Label(title, systemImage: symbol).font(.headline).foregroundStyle(color)
                ForEach(phrases.indices, id: \.self) { index in
                    Text(verbatim: phrases[index]).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func check(allowModel: Bool) {
        editing = false
        checking?.cancel()
        let response = draft
        checking = Task {
            let result = await Explanation.evaluate(card: card, response: response, allowModel: allowModel)
            guard !Task.isCancelled else { return }
            checking = nil
            report = result
        }
    }
}
