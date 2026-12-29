import CardKit
import SwiftUI
import UniformTypeIdentifiers

struct ImportFlow: View {
    let source: URL?
    @Environment(Workspace.self) private var model
    @State private var session = ImportSession()
    @State private var picker = false
    @State private var opened = false
    @State private var target = false
    @State private var rows: [Flashcard] = []
    @State private var page = 0
    @State private var more = false
    @State private var loading = false
    @State private var warningsShown = false

    private var intro: Bool { session.file == nil }
    private var title: String {
        #if os(iOS)
            intro ? "Import Decks" : "Preview"
        #else
            intro ? "Import Decks" : "Review Import"
        #endif
    }

    private var action: String {
        if session.saving { return "Importing…" }
        if intro { return "Choose File…" }
        #if os(iOS)
            return "Import"
        #else
            return "Import \(session.count) \(session.count == 1 ? "Card" : "Cards")"
        #endif
    }

    var body: some View {
        @Bindable var session = session
        EditorFrame(
            title: title, action: action,
            disabled: intro ? session.reading : !session.canSave,
            save: { if intro { choose() } else { session.save(into: model) } }
        ) {
            VStack(spacing: 0) {
                if let issue = session.issue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        .padding(12)
                }
                if session.reading && !session.progressText.isEmpty {
                    ProgressView("Downloading \(session.progressText)…", value: session.fraction)
                        .frame(maxWidth: 300).padding()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if session.reading || session.saving {
                    ProgressView(session.reading ? "Reading decks…" : "Saving to your library…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let file = session.file {
                    review(file)
                } else {
                    welcome
                }
            }
        }
        .alert(
            "Download linked images?",
            isPresented: Binding(
                get: { session.imageRequest != nil },
                set: { if !$0 { session.imageRequest = nil } }),
            presenting: session.imageRequest
        ) { request in
            Button("Download Images") {
                session.open(request.source, existing: model.decks, download: request.links)
            }
            if request.links.canSkip {
                Button("Continue Without Linked Images") {
                    session.open(request.source, existing: model.decks, skipImages: true)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            let links = request.links
            let hosts = links.hosts.joined(separator: ", ")
            let images = links.count == 1 ? "1 image" : "\(links.count) images"
            Text(
                "This file links to \(images) on \(hosts). Downloading contacts these sites and any redirects. Images are saved for offline study when you import."
            )
        }
        .disabled(session.saving)
        .interactiveDismissDisabled(session.saving)
        .onDisappear { session.cancel() }
        .onAppear {
            if let source, !opened {
                opened = true
                open(source)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard intro, let url = urls.first, url.isFileURL else { return false }
            open(url)
            return true
        } isTargeted: {
            target = $0
        }
        #if os(macOS)
            .frame(width: intro ? 555 : 790, height: intro ? 530 : 680)
        #else
            .fileImporter(isPresented: $picker, allowedContentTypes: Workspace.types) { result in
                do { open(try result.get()) } catch { session.issue = error.localizedDescription }
            }
        #endif
    }

    private var welcome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ZStack {
                    ForEach([Theme.citrus, .mint, .iris], id: \.self) { theme in
                        let i = theme == .iris ? 0 : (theme == .mint ? 1 : -1)
                        RoundedRectangle(cornerRadius: 11)
                            .fill(theme.paper.gradient)
                            .overlay {
                                DeckIllustration(theme: theme).frame(width: 72, height: 72)
                            }.frame(width: 123, height: 79)
                            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(theme.ink.opacity(0.10)))
                            .shadow(color: theme.ink.opacity(0.14), radius: 4, y: 3)
                            .rotationEffect(.degrees(Double(i) * 15))
                            .offset(x: CGFloat(i) * 68, y: CGFloat(abs(i)) * 9)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 125)
                Text("Bring your decks from Anki").font(.title2.bold()).frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 13) {
                    instruction(
                        1, "In Anki, choose File → Export and select a deck package (.apkg) or collection (.colpkg).")
                    instruction(
                        2, "Include media for images and audio. Include scheduling if you want to keep your intervals.")
                    instruction(
                        3,
                        "Choose the file here. Preview the cards, pick decks and review category suggestions before importing."
                    )
                }
                Text("You can also import .anki2, .anki21, CSV, TSV and TXT files.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let sample = Bundle.main.url(forResource: "Motion", withExtension: "apkg") {
                    Button("Preview Sample Deck", systemImage: "rectangle.stack") { open(sample) }
                        .buttonStyle(.borderless).frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 28).padding(.vertical, 15)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { if target { RoundedRectangle(cornerRadius: 16).strokeBorder(.tint, lineWidth: 2).padding(8) } }
    }

    private func instruction(_ number: Int, _ body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)").font(.callout.weight(.semibold)).foregroundStyle(.indigo)
                .frame(width: 23, height: 23).background(.indigo.opacity(0.11), in: .circle)
            Text(body).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func review(_ file: StagedImport) -> some View {
        @Bindable var session = session
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(file.filename, systemImage: "doc").font(.headline).lineLimit(1).truncationMode(
                                .middle)
                            let decks =
                                file.decks.count == 1
                                ? "1 deck" : "\(session.included.count) of \(file.decks.count) decks"
                            Text("\(decks) · \(session.count) \(session.count == 1 ? "card" : "cards")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Menu {
                            Button("Choose Another File…") { choose() }
                            if file.decks.count > 1 {
                                Button("Select All Decks") { session.included = Set(session.decks.map(\.id)) }
                                Button("Deselect All") { session.included.removeAll() }
                            }
                        } label: {
                            Label("Import Options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                        }.fixedSize().disabled(session.suggesting)
                    }
                    if !file.warnings.isEmpty {
                        DisclosureGroup(isExpanded: $warningsShown) {
                            ForEach(file.warnings, id: \.self) { warning in
                                Text(warning).fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                            }
                        } label: {
                            Label("Import notes (\(file.warnings.count))", systemImage: "exclamationmark.triangle")
                        }
                        .font(.callout)
                    }
                    if file.decks.contains(where: { $0.reviewed > 0 }) {
                        Toggle("Keep approximate Anki review intervals", isOn: $session.keepScheduling)
                    }
                    if file.decks.count > 1 { deckList(file).disabled(session.suggesting) }
                    Divider()
                    if let summary = session.selected, let i = session.decks.firstIndex(where: { $0.id == summary.id })
                    {
                        HStack(spacing: 14) {
                            coverMenu(summary, deck: $session.decks[i])
                            VStack(alignment: .leading, spacing: 8) {
                                TextField("Deck name", text: $session.decks[i].name)
                                    .font(.headline).textFieldStyle(.roundedBorder)
                                HStack {
                                    Text("\(summary.total) \(summary.total == 1 ? "card" : "cards")")
                                        .font(.callout).foregroundStyle(.secondary)
                                    Spacer()
                                    Toggle("Question Bank", isOn: $session.decks[i].isBank)
                                        .fixedSize().controlSize(.small)
                                }
                                if model.decks.contains(where: {
                                    $0.deck.name.caseInsensitiveCompare(summary.deck.name) == .orderedSame
                                }) {
                                    Text("A deck with this name exists. This import creates a separate copy.")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .disabled(!session.included.contains(summary.id))
                        suggestionBox(summary)
                        HStack {
                            #if os(macOS)
                                Text("Card preview").font(.headline)
                            #else
                                Text("Cards").font(.headline)
                            #endif
                            Spacer()
                            TextField("Search cards and tags", text: $session.search).textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 220)
                        }
                        .id("preview")
                        if loading {
                            ProgressView().frame(maxWidth: .infinity)
                        } else if rows.isEmpty {
                            Text("No matching cards").foregroundStyle(.secondary)
                        }
                        ForEach(rows) { row in
                            Divider()
                            ImportCardRow(card: row, file: file, session: session)
                                .disabled(!session.included.contains(summary.id))
                        }
                        if more || page > 0 {
                            HStack {
                                Button("Previous") { page -= 1 }.disabled(page == 0)
                                Spacer()
                                Text("Page \(page + 1)").foregroundStyle(.secondary)
                                Spacer()
                                Button("Next") { page += 1 }.disabled(!more)
                            }
                        }
                    }
                }
                .padding(20)
            }
            .onChange(of: page) { proxy.scrollTo("preview", anchor: .top) }
            .onChange(of: session.selectedID) {
                page = 0
                session.search = ""
            }
            .onChange(of: session.search) { page = 0 }
            .task(id: PageKey(deck: session.selectedID, search: session.search, page: page)) { await load(file) }
        }
    }

    private func coverMenu(_ summary: DeckSummary, deck: Binding<Deck>) -> some View {
        let preview = DeckSummary(
            deck: deck.wrappedValue, total: summary.total, due: summary.due,
            reviewed: summary.reviewed, starred: summary.starred, previews: summary.previews)
        return Menu {
            Picker("Color", selection: deck.theme) {
                ForEach(Theme.allCases, id: \.self) { theme in Text(theme.rawValue.capitalized).tag(theme) }
            }
            Picker("Icon", selection: deck.icon) {
                ForEach(DeckIcon.allCases, id: \.self) { icon in
                    Label(icon.rawValue.capitalized, systemImage: icon.symbol).tag(Optional(icon))
                }
            }
        } label: {
            #if os(macOS)
                DeckStack(summary: preview).frame(width: 126)
            #else
                DeckIllustration(theme: preview.deck.theme, icon: preview.deck.coverIcon)
                    .frame(width: 46, height: 46)
                    .background(preview.deck.theme.paper, in: .rect(cornerRadius: 9))
            #endif
        }
        .menuStyle(.borderlessButton).fixedSize()
        .accessibilityLabel("Change cover").help("Change cover color and icon")
    }

    private func deckList(_ file: StagedImport) -> some View {
        VStack(spacing: 0) {
            ForEach(file.decks) { deck in
                HStack(spacing: 10) {
                    Button {
                        if !session.included.insert(deck.id).inserted { session.included.remove(deck.id) }
                    } label: {
                        Image(systemName: session.included.contains(deck.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(session.included.contains(deck.id) ? Color.accentColor : .secondary)
                            .font(.title3).frame(width: 32, height: 36).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel("Include \(deck.deck.name)")
                        .accessibilityAddTraits(session.included.contains(deck.id) ? .isSelected : [])
                    Button {
                        session.selectedID = deck.id
                    } label: {
                        HStack {
                            Text(deck.deck.name).lineLimit(1).truncationMode(.middle)
                                .fontWeight(session.selectedID == deck.id ? .semibold : .regular)
                            Spacer()
                            if let result = session.suggested[deck.id], !result.values.isEmpty {
                                Image(systemName: "tag.fill").foregroundStyle(.indigo).accessibilityLabel("Categorized")
                            }
                            Text("\(deck.total)").foregroundStyle(.secondary)
                            Image(systemName: session.selectedID == deck.id ? "chevron.down" : "chevron.right")
                                .font(.caption).foregroundStyle(.secondary)
                        }.frame(minHeight: 38).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Preview \(deck.deck.name)")
                }
                .padding(.horizontal, 8)
                .background(
                    session.selectedID == deck.id ? Color.accentColor.opacity(0.10) : .clear,
                    in: .rect(cornerRadius: 10))
            }
        }
    }

    private func suggestionBox(_ deck: DeckSummary) -> some View {
        @Bindable var session = session
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Categories", systemImage: "tag").font(.headline)
                Spacer()
                if SuggestionMethod.unavailableReason == nil {
                    Picker("Method", selection: $session.method) {
                        ForEach(SuggestionMethod.allCases, id: \.self) { method in Text(method.rawValue).tag(method) }
                    }.labelsHidden().pickerStyle(.menu).fixedSize().disabled(session.suggesting)
                }
            }
            if session.suggesting {
                ProgressView(value: session.fraction)
                HStack {
                    Text(session.progressText).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Stop") { session.cancel() }
                }
            } else {
                if let results = session.suggested[deck.id] {
                    Text("\(results.values.count) suggestions · \(results.preserved) existing categories kept")
                        .font(.callout.weight(.medium))
                    if results.modelCount > 0 {
                        Text("Apple Intelligence classified \(results.modelCount) of the suggestions.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if results.fallbackCount > 0 {
                        Text(
                            "The model couldn’t classify \(results.fallbackCount) cards. Cardstock tried local rules for those cards."
                        )
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Clear Suggestions") { session.suggested[deck.id] = nil }
                        .buttonStyle(.borderless)
                } else {
                    Text(suggestionExplanation)
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Suggest Categories", systemImage: session.method == .intelligence ? "sparkles" : "tag") {
                        session.categorize()
                    }.buttonStyle(.bordered).disabled(!session.included.contains(deck.id))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(.indigo.opacity(0.065), in: .rect(cornerRadius: 15))
    }

    private var suggestionExplanation: String {
        if let reason = SuggestionMethod.unavailableReason {
            return reason + " Use tags and text patterns on this device. Existing categories stay in place."
        }
        return session.method == .intelligence
            ? "Use tags, text patterns and Apple Intelligence on this device for this deck. Review each suggestion below."
            : "Use tags and text patterns in this deck. Existing categories stay in place."
    }

    private struct PageKey: Equatable {
        let deck: String
        let search: String
        let page: Int
    }

    private func load(_ file: StagedImport) async {
        let request = PageKey(deck: session.selectedID, search: session.search, page: page)
        do {
            if !request.search.isEmpty { try await Task.sleep(for: .milliseconds(150)) }
            loading = true
            rows.removeAll()
            let cards = try await Task.detached(priority: .userInitiated) {
                try file.preview(deckID: request.deck, query: request.search, limit: 26, offset: request.page * 25)
            }.value
            try Task.checkCancellation()
            rows = Array(cards.prefix(25))
            more = cards.count > 25
            loading = false
        } catch is CancellationError {} catch {
            loading = false
            session.issue = error.localizedDescription
        }
    }

    private func choose() {
        #if os(macOS)
            guard let window = NSApp.keyWindow else { return }
            let panel = NSOpenPanel()
            panel.allowedContentTypes = Workspace.types
            panel.prompt = "Preview"
            panel.message = "Choose an Anki package, collection or text file."
            panel.beginSheetModal(for: window) { response in
                if response == .OK, let url = panel.url { open(url) }
            }
        #else
            picker = true
        #endif
    }

    private func open(_ url: URL) { session.open(url, existing: model.decks) }
}

private struct ImportCardRow: View {
    let card: Flashcard
    let file: StagedImport
    let session: ImportSession
    @State private var expanded = false
    @State private var revealDiagram = false

    var body: some View {
        #if os(macOS)
            HStack(alignment: .top, spacing: 18) {
                faces
                category.frame(width: 195)
            }
        #else
            VStack(alignment: .leading, spacing: 10) {
                faces
                category
            }
        #endif
    }

    private var faces: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                expanded.toggle()
                revealDiagram = false
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        MathText(card.front.isEmpty ? "Media prompt" : card.front, compact: !expanded).fontWeight(
                            .medium)
                        Spacer()
                        if card.frontImage != nil || card.backImage != nil || card.frontAudio != nil
                            || card.backAudio != nil
                        {
                            Image(systemName: "paperclip").foregroundStyle(.secondary)
                        }
                    }
                    MathText(card.answerPreview, compact: !expanded)
                        .foregroundStyle(MathMarkup(card.back).hasMath ? Color.primary : Color.secondary)
                }
                .lineLimit(expanded ? nil : 2).fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded {
                if !card.tags.isEmpty {
                    Text(card.tags.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
                if let mask = card.occlusion, let id = card.frontImage, let data = try? file.media(id) {
                    MaskedPicture(data: data, mask: mask, revealed: revealDiagram, maximumHeight: 220)
                    Button(revealDiagram ? "Hide Label" : "Reveal Label") { revealDiagram.toggle() }
                        .buttonStyle(.borderless)
                } else {
                    AttachmentView(
                        image: card.frontImage.flatMap { try? file.media($0) },
                        audio: card.frontAudio.flatMap { try? file.media($0) })
                    AttachmentView(
                        image: card.backImage.flatMap { try? file.media($0) },
                        audio: card.backAudio.flatMap { try? file.media($0) })
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var category: some View {
        HStack(spacing: 5) {
            if session.edits[card.id] == nil, session.suggested[card.deckID]?.values[card.id] != nil {
                Image(systemName: "tag.fill").font(.caption).foregroundStyle(.indigo).accessibilityLabel("Suggested")
            }
            TextField("Category", text: Binding(get: { session.category(card) }, set: { session.edits[card.id] = $0 }))
                .textFieldStyle(.roundedBorder).accessibilityLabel("Category for \(card.front.prefix(50))")
            Menu {
                Button("Uncategorized") { session.edits[card.id] = "" }
                if session.edits[card.id] != nil { Button("Reset") { session.edits[card.id] = nil } }
                Divider()
                ForEach(session.allCategories, id: \.self) { name in Button(name) { session.edits[card.id] = name } }
            } label: {
                Label("Choose Category", systemImage: "chevron.down.circle").labelStyle(.iconOnly)
            }.fixedSize()
        }
    }
}
