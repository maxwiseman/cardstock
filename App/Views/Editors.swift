import AVFoundation
import CardKit
import SwiftUI
import UniformTypeIdentifiers

struct EditorFrame<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isEnabled) private var enabled
    @State private var confirmingDiscard = false
    let title: String
    var action: String = "Save"
    var disabled = false
    var hasChanges = false
    /// False while Return belongs to a text field.
    var returnSaves = true
    let save: () -> Void
    @ViewBuilder var content: Content

    private func requestDismissal() {
        guard enabled else { return }
        if hasChanges { confirmingDiscard = true } else { dismiss() }
    }

    private var cancel: some View {
        Button("Cancel", systemImage: "xmark", role: .cancel, action: requestDismissal)
            #if os(macOS)
                .labelStyle(.titleOnly)
                .keyboardShortcut(.cancelAction)
            #else
                .labelStyle(.iconOnly)
            #endif
            .confirmationDialog("Discard your changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
    }

    var body: some View {
        #if os(macOS)
            VStack(spacing: 0) {
                Text(title).font(.headline).padding(.vertical, 18)
                Divider()
                content
                Divider()
                HStack {
                    Spacer()
                    cancel
                    Button(action, action: save).keyboardShortcut(returnSaves ? .defaultAction : nil)
                        .disabled(disabled)
                }.padding(16)
            }
            .interactiveDismissDisabled(hasChanges || !enabled)
            .onExitCommand(perform: requestDismissal)
        #else
            NavigationStack {
                content
                    .navigationTitle(title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { cancel }
                        ToolbarItem(placement: .confirmationAction) { Button(action, action: save).disabled(disabled) }
                    }
            }.interactiveDismissDisabled(hasChanges || !enabled)
        #endif
    }
}

struct DeckEditor: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    let deck: Deck?
    @State private var draft: Deck
    @State private var initial: Deck?
    @State private var issue: String?
    @FocusState private var focused: Bool

    init(deck: Deck?) {
        self.deck = deck
        var copy = deck ?? Deck(name: "")
        copy.icon = copy.coverIcon
        _draft = State(initialValue: copy)
    }

    private var preview: DeckSummary {
        let current = model.summary(draft.id)
        let name = draft.name.isEmpty ? "New deck" : draft.name
        return DeckSummary(
            deck: draft, total: current?.total ?? 0, due: current?.due ?? 0, reviewed: current?.reviewed ?? 0,
            starred: current?.starred ?? 0,
            previews: current?.previews.isEmpty == false ? current?.previews ?? [] : [name])
    }

    var body: some View {
        EditorFrame(
            title: deck == nil ? "New Deck" : "Edit Deck", action: deck == nil ? "Create" : "Save",
            disabled: draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            hasChanges: initial != nil && initial != draft, save: save
        ) {
            Form {
                Section {
                    TextField("Name", text: $draft.name, prompt: Text("Deck name")).focused($focused)
                }
                Section("Cover") {
                    #if os(macOS)
                        HStack(spacing: 24) {
                            DeckStack(summary: preview).frame(width: 172)
                            CoverOptions(draft: $draft)
                        }.padding(.vertical, 5)
                    #else
                        DeckStack(summary: preview).frame(width: 176)
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                        CoverOptions(draft: $draft)
                    #endif
                }
                Section { SpeechOptions(draft: $draft) }
                Section {
                    Picker("Scheduler", selection: $draft.algorithm) {
                        ForEach(Algorithm.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                } footer: {
                    Text(
                        draft.algorithm == .fsrs
                            ? "FSRS uses recall difficulty and memory stability. It targets 90% retention."
                            : "Experimental model based on Duolingo research. It estimates how quickly recall fades and targets 85% retention."
                    )
                }
                Section {
                    Toggle("Question Bank", isOn: $draft.isBank)
                } footer: {
                    Text(
                        "Show this deck in Question Banks so you and your agents can find it quickly. All decks support random draws."
                    )
                }
                if let issue { Text(issue).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
        }
        .onAppear {
            guard initial == nil else { return }
            if deck == nil {
                draft.isBank = model.current == .banks
                focused = true
            }
            initial = draft
        }
        #if os(macOS)
            .frame(width: 600, height: 695)
        #endif
    }

    private func save() {
        do {
            if let deck, try model.library.deck(draft.id) != deck {
                throw LibraryError("This deck changed while you were editing. Reopen it to see the latest version.")
            }
            try model.library.save(draft)
            model.refresh()
            dismiss()
            if deck == nil { model.navigate(.deck(draft.id)) }
        } catch { issue = error.localizedDescription }
    }
}

private struct CoverOptions: View {
    @Binding var draft: Deck
    private let columns = Array(repeating: GridItem(.flexible(minimum: 24), spacing: 8), count: 6)

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            heading("Color", value: draft.theme.rawValue.capitalized)
            LazyVGrid(columns: columns) {
                ForEach(Theme.allCases, id: \.self) { theme in
                    Button {
                        draft.theme = theme
                    } label: {
                        Circle().fill(theme.paper).frame(width: 30, height: 30)
                            .overlay {
                                if draft.theme == theme {
                                    Image(systemName: "checkmark").bold().foregroundStyle(theme.ink)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 42)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.rawValue.capitalized)
                    .accessibilityAddTraits(draft.theme == theme ? .isSelected : [])
                    .help(theme.rawValue.capitalized)
                }
            }
            heading("Icon", value: draft.coverIcon.rawValue.capitalized)
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(DeckIcon.allCases, id: \.self) { icon in
                    let selected = draft.coverIcon == icon
                    Button {
                        draft.icon = icon
                    } label: {
                        DeckIllustration(theme: draft.theme, icon: icon)
                            .aspectRatio(1, contentMode: .fit)
                            .frame(maxWidth: 38, maxHeight: 38)
                            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
                            .background(draft.theme.paper, in: .rect(cornerRadius: 10))
                            .overlay(alignment: .topTrailing) {
                                if selected {
                                    RoundedRectangle(cornerRadius: 10)
                                        .strokeBorder(.white, lineWidth: 2)
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 11)
                                                .stroke(Color.accentColor, lineWidth: 3)
                                        }
                                        .overlay(alignment: .topTrailing) {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 9, weight: .heavy))
                                                .foregroundStyle(.white)
                                                .frame(width: 16, height: 16)
                                                .background(Color.accentColor, in: .circle)
                                                .overlay(Circle().stroke(.white, lineWidth: 1.5))
                                                .offset(x: 4, y: -4)
                                        }
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(icon.rawValue.capitalized)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .help(icon.rawValue.capitalized)
                }
            }
        }.padding(.horizontal, 3).padding(.vertical, 2)
    }

    private func heading(_ title: String, value: String) -> some View {
        HStack {
            Text(title).font(.callout.weight(.medium))
            Spacer()
            Text(value).font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct CardEditor: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    let original: Flashcard
    @State private var card: Flashcard
    @State private var tags: String
    @State private var picking = false
    @State private var pickingFront = true
    @State private var pickingImage = true
    @State private var images: [Bool: Data] = [:]
    @State private var audio: [Bool: Data] = [:]
    @State private var preview = false
    @State private var quizOptions = false
    @State private var quizDraft: QuizDraft
    @State private var related = Set<String>()
    @State private var originalLinks = Set<String>()
    @State private var issue: String?
    @State private var existing = false
    @State private var initialized = false
    @State private var history = false
    @State private var blankEdits: [Cloze] = []
    @State private var pendingBlank: Cloze?
    @FocusState private var focused: Bool?
    @State private var frontSelection: TextSelection?
    @State private var backSelection: TextSelection?

    init(card: Flashcard) {
        original = card
        _card = State(initialValue: card)
        _quizDraft = State(initialValue: QuizDraft(card))
        _tags = State(initialValue: card.tags.joined(separator: " "))
    }

    var deck: Deck? { model.summary(card.deckID)?.deck }

    private var hasChanges: Bool {
        card != original || !images.isEmpty || !audio.isEmpty || related != originalLinks
            || tags != original.tags.joined(separator: " ")
            || quizDraft.changed(from: original)
    }

    var body: some View {
        let quizIssue = quizDraft.validationIssue(for: card.back)
        EditorFrame(
            title: existing ? "Edit Card" : "New Card", action: existing ? "Save" : "Add Card",
            disabled: !valid(true) || !valid(false) || quizIssue != nil, hasChanges: hasChanges, save: save
        ) {
            VStack(spacing: 0) {
                Picker("Card editor", selection: $quizOptions) {
                    Text("Card").tag(false)
                    Text("Quiz & Links").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 320).padding(.horizontal, 18).padding(.top, 15)
                if let message = quizIssue ?? issue {
                    Text(message).foregroundStyle(.red).padding(.horizontal, 18).padding(.top, 8)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if quizOptions {
                            QuizEditor(card: card, draft: $quizDraft, related: $related)
                        } else {
                            HStack {
                                if existing {
                                    Text(deck?.name ?? "Deck").font(.headline).lineLimit(1)
                                } else {
                                    Picker("Deck", selection: $card.deckID) {
                                        ForEach(model.decks) { Text($0.deck.name).tag($0.id) }
                                    }.labelsHidden().fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                                if existing {
                                    Button("Card History", systemImage: "clock.arrow.circlepath") { history = true }
                                        .labelStyle(.iconOnly).help("Card history")
                                }
                                Button {
                                    card.starred.toggle()
                                } label: {
                                    Image(systemName: card.starred ? "star.fill" : "star").foregroundStyle(
                                        card.starred ? .orange : Color.secondary)
                                }.accessibilityLabel("Star")
                                Button {
                                    swap()
                                } label: {
                                    Image(systemName: "arrow.up.arrow.down")
                                }
                                .accessibilityLabel("Swap sides").help("Swap sides")
                                Button {
                                    preview.toggle()
                                } label: {
                                    Image(systemName: preview ? "pencil" : "eye")
                                }
                                .accessibilityLabel(preview ? "Edit" : "Preview").help("Preview")
                            }
                            .buttonStyle(.borderless)
                            side(true)
                            side(false)
                            CategoryField(
                                deckID: card.deckID,
                                name: Binding(get: { card.category ?? "" }, set: { card.category = $0 }))
                            TextField("Tags separated by spaces", text: $tags).textFieldStyle(.roundedBorder)
                            CardDetails(card: $card)
                        }
                    }
                    .padding(20)
                }
                .id(quizOptions)
            }
        }
        #if os(macOS)
            .frame(width: 570, height: 650)
        #endif
        .sheet(isPresented: $history) { CardHistoryView(card: original) }
        .alert(
            "Replace the current answer?",
            isPresented: Binding(get: { pendingBlank != nil }, set: { if !$0 { pendingBlank = nil } }),
            presenting: pendingBlank
        ) { edit in
            Button("Replace Answer", role: .destructive) { makeBlank(edit) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The selection will become the answer on the back of this card.")
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            existing = (try? model.library.card(original.id)) != nil
            if !existing {
                focused = true
            } else {
                do {
                    originalLinks = Set(try model.library.relatedCards(to: original).map(\.id))
                    related = originalLinks
                } catch { issue = error.localizedDescription }
            }
        }
        .onChange(of: card.deckID) { related.removeAll() }
        .fileImporter(isPresented: $picking, allowedContentTypes: pickingImage ? [.image] : [.audio]) { result in
            do {
                let url = try result.get()
                let scope = url.startAccessingSecurityScopedResource()
                defer { if scope { url.stopAccessingSecurityScopedResource() } }
                guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 20_000_000 else {
                    throw LibraryError("Choose a file smaller than 20 MB.")
                }
                let data = try Data(contentsOf: url)
                if pickingImage { images[pickingFront] = data } else { audio[pickingFront] = data }
            } catch { issue = error.localizedDescription }
        }
    }

    private func valid(_ front: Bool) -> Bool {
        !(front ? card.front : card.back).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || images[front] != nil || audio[front] != nil || (front ? card.frontImage : card.backImage) != nil
            || (front ? card.frontAudio : card.backAudio) != nil
    }

    private func side(_ front: Bool) -> some View {
        let imageID = front ? card.frontImage : card.backImage
        let audioID = front ? card.frontAudio : card.backAudio
        let text = front ? card.front : card.back
        let hasMath = MathMarkup(text).hasMath
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(front ? "Front" : "Back").font(.headline).foregroundStyle(.secondary)
                SpeakButton(
                    text: text, side: front ? "front" : "back",
                    language: front ? deck?.frontLanguage : deck?.backLanguage)
                Spacer()
                if !preview {
                    if front && focused == true { blankControl }
                    Menu {
                        Button("Inline Formula") { insertMath(front, display: false) }
                        Button("Display Formula") { insertMath(front, display: true) }
                        Divider()
                        Button("Fraction") { insertMath(front, template: #"\frac{a}{b}"#) }
                        Button("Square Root") { insertMath(front, template: #"\sqrt{x}"#) }
                        Button("Integral") { insertMath(front, template: #"\int_a^b f(x)\,dx"#) }
                        Button("Summation") { insertMath(front, template: #"\sum_{i=1}^{n} x_i"#) }
                        Button("Quadratic Formula") {
                            insertMath(front, template: #"x = \frac{-b \pm \sqrt{b^2-4ac}}{2a}"#)
                        }
                    } label: {
                        Label("LaTeX", systemImage: "function")
                            #if os(iOS)
                                .labelStyle(.iconOnly)
                            #endif
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("Insert a formula or wrap the selected text in LaTeX delimiters")
                    Menu {
                        Button("Add Image…", systemImage: "photo") { pick(front, image: true) }
                        Button("Add Audio…", systemImage: "waveform") { pick(front, image: false) }
                        if imageID != nil || images[front] != nil {
                            Button("Remove Image", role: .destructive) {
                                images[front] = nil
                                if front { card.frontImage = nil } else { card.backImage = nil }
                            }
                        }
                        if audioID != nil || audio[front] != nil {
                            Button("Remove Audio", role: .destructive) {
                                audio[front] = nil
                                if front { card.frontAudio = nil } else { card.backAudio = nil }
                            }
                        }
                    } label: {
                        Label("Attach", systemImage: "paperclip")
                            #if os(iOS)
                                .labelStyle(.iconOnly)
                            #endif
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
            }
            if preview {
                MathText(text, size: 24, inlineSize: 21, centered: true, showsErrors: true).font(
                    .system(.title2, design: .serif)
                )
                .multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 100)
            } else {
                TextEditor(text: front ? $card.front : $card.back, selection: front ? $frontSelection : $backSelection)
                    .scrollContentBackground(.hidden)
                    .font(hasMath ? .system(.body, design: .monospaced) : .body)
                    .autocorrectionDisabled(hasMath)
                    .focused($focused, equals: front)
                    .frame(minHeight: 100)
                    .overlay(alignment: .topLeading) {
                        if front && text.isEmpty {
                            Text("Type a question or select words to make a blank.")
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 5)
                                #if os(iOS)
                                    .padding(.top, 8)
                                #endif
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel(front ? "Front" : "Back")
                    .accessibilityHint(front ? "Select words to make a blank." : "")
                if hasMath {
                    Divider()
                    MathText(text, size: 21, inlineSize: 16, centered: true, showsErrors: true)
                        .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 5)
                }
            }
            AttachmentView(image: images[front] ?? lookup(imageID), audio: audio[front] ?? lookup(audioID))
        }
        .padding(14)
        .background((deck?.theme.accent ?? .blue).opacity(0.065), in: .rect(cornerRadius: 15))
        .overlay(
            RoundedRectangle(cornerRadius: 15).strokeBorder(
                focused == front ? Color.accentColor : .secondary.opacity(0.22)))
    }

    private var proposedBlank: Cloze? {
        guard let frontSelection else { return nil }
        let ranges: [Range<String.Index>]
        switch frontSelection.indices {
        case .selection(let range): ranges = [range]
        case .multiSelection(let selections): ranges = Array(selections.ranges)
        @unknown default: return nil
        }
        return Cloze(front: card.front, back: card.back, selections: ranges, previous: blankEdits.last)
    }

    @ViewBuilder private var blankControl: some View {
        if let edit = proposedBlank {
            Button {
                if edit.replacesAnswer { pendingBlank = edit } else { makeBlank(edit) }
            } label: {
                ViewThatFits(in: .horizontal) {
                    Text("Make Blank").fixedSize()
                    Image(systemName: "rectangle.dashed")
                }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Make Blank")
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .help("Move the selected words to the back as the answer")
        } else if let edit = blankEdits.last, edit.front == card.front, edit.answer == card.back {
            Button("Undo Blank", systemImage: "arrow.uturn.backward") {
                frontSelection = nil
                backSelection = nil
                card.front = edit.originalFront
                card.back = edit.originalBack
                _ = blankEdits.popLast()
                focused = true
            }
            .buttonStyle(.borderless).labelStyle(.iconOnly).help("Undo blank")
        }
    }

    private func makeBlank(_ edit: Cloze) {
        guard card.front == edit.originalFront, card.back == edit.originalBack else { return }
        backSelection = nil
        card.front = edit.front
        card.back = edit.answer
        frontSelection = .init(insertionPoint: edit.insertion)
        if blankEdits.last?.front != edit.originalFront { blankEdits.removeAll() }
        if blankEdits.count == 20 { blankEdits.removeFirst() }
        blankEdits.append(edit)
        focused = true
    }

    private func insertMath(_ front: Bool, display: Bool = true, template: String? = nil) {
        var value = front ? card.front : card.back
        var range = value.endIndex..<value.endIndex
        if let selection = front ? frontSelection : backSelection,
            case .selection(let selected) = selection.indices,
            selected.lowerBound >= value.startIndex, selected.upperBound <= value.endIndex
        {
            range = selected
        }
        let prefix = display ? #"\["# : #"\("#
        let suffix = display ? #"\]"# : #"\)"#
        let content = template ?? (range.isEmpty ? "x^2" : String(value[range]))
        let start = value.distance(from: value.startIndex, to: range.lowerBound) + prefix.count
        value.replaceSubrange(range, with: prefix + content + suffix)
        let a = value.index(value.startIndex, offsetBy: start, limitedBy: value.endIndex) ?? value.endIndex
        let b = value.index(a, offsetBy: content.count, limitedBy: value.endIndex) ?? value.endIndex
        if front {
            card.front = value
            frontSelection = .init(range: a..<b)
        } else {
            card.back = value
            backSelection = .init(range: a..<b)
        }
        focused = front
    }
    private func lookup(_ id: String?) -> Data? { id.flatMap { try? model.library.media($0) } }
    private func pick(_ front: Bool, image: Bool) {
        pickingFront = front
        pickingImage = image
        picking = true
    }
    private func swap() {
        frontSelection = nil
        backSelection = nil
        (card.front, card.back) = (card.back, card.front)
        (card.frontImage, card.backImage) = (card.backImage, card.frontImage)
        (card.frontAudio, card.backAudio) = (card.backAudio, card.frontAudio)
        images = Dictionary(uniqueKeysWithValues: images.map { (!$0.key, $0.value) })
        audio = Dictionary(uniqueKeysWithValues: audio.map { (!$0.key, $0.value) })
    }
    private func save() {
        do {
            if existing, try model.library.card(card.id) != original {
                throw LibraryError(
                    "This card changed while you were editing it. Reopen the card to see the latest version.")
            }
            var draft = card
            draft.tags = tags.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
            try quizDraft.apply(to: &draft)
            try model.library.commit(
                draft, images: images, audio: audio, related: related == originalLinks ? nil : related)
            model.refresh()
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

struct AttachmentView: View {
    let image: Data?
    let audio: Data?
    @State private var player: AVAudioPlayer?
    @State private var failed = false

    var body: some View {
        if let image {
            #if os(macOS)
                if let value = NSImage(data: image) { display(Image(nsImage: value)) }
            #else
                if let value = UIImage(data: image) { display(Image(uiImage: value)) }
            #endif
        }
        if let audio {
            Button(failed ? "Audio unavailable" : "Play Audio", systemImage: "speaker.wave.2") {
                do {
                    player = try AVAudioPlayer(data: audio)
                    failed = player?.play() != true
                } catch { failed = true }
            }
            .onDisappear { player?.stop() }
            .onChange(of: audio) {
                player?.stop()
                failed = false
            }
        }
    }

    private func display(_ image: Image) -> some View {
        image.resizable().scaledToFit().background(.white).frame(maxWidth: .infinity, maxHeight: 210)
    }
}
