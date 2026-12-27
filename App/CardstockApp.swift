import CardKit
import CloudKit
import SwiftUI

#if os(macOS)
    import CardstockServer

    @main
    enum MacEntry {
        @MainActor static func main() async {
            let arguments = CommandLine.arguments.dropFirst()
            guard arguments.first == "--mcp" else {
                CardstockApp.main()
                return
            }
            guard arguments.dropFirst().allSatisfy({ $0 == "--read-only" }) else {
                FileHandle.standardError.write(Data("Usage: Cardstock --mcp [--read-only]\n".utf8))
                exit(1)
            }
            await MCPServer.run(arguments: arguments.dropFirst()) {
                UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[StudyIntegration.mcpKey] as? Bool == true
            }
        }
    }

    struct StudyScope {
        let category: String?
        let hasReady: Bool
        let hasCards: Bool
        let start: @MainActor (StudyMode) -> Void
    }

    extension FocusedValues {
        @Entry var studyScope: StudyScope?
    }

    struct StudyCommands: Commands {
        let model: Workspace
        @FocusedValue(\.studyScope) private var scope

        var body: some Commands {
            CommandMenu("Study") {
                Group {
                    Button("Review Cards") { study(.review) }
                        .keyboardShortcut("r").disabled(
                            !(scope?.hasReady ?? ((model.selected?.ready ?? model.ready) > 0)))
                    Button("Practice") { study(.practice) }.keyboardShortcut("p")
                    Button("Quiz") { study(.quiz) }.keyboardShortcut("q", modifiers: [.command, .shift])
                    Button("Write") { study(.write) }.keyboardShortcut("k")
                }
                .disabled(model.isPresenting || !(scope?.hasCards ?? ((model.selected?.total ?? model.count) > 0)))
                Divider()
                Button("Study Tools…") {
                    if let deck = model.selected?.deck { model.sheet = .tools(deck, .overview) }
                }.keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(model.isPresenting || (model.selected?.total ?? 0) == 0)
            }
        }

        private func study(_ mode: StudyMode) {
            if let scope { scope.start(mode) } else { model.start(mode, deckID: model.selected?.id) }
        }
    }
#endif

#if !os(macOS)
@main
#endif
struct CardstockApp: App {
    private let workspace: Result<Workspace, Error> = Result { try Workspace() }
    #if os(macOS)
        @FocusedValue(\.studyScope) private var scope
    #endif

    var body: some Scene {
        #if os(macOS)
            Window("Cardstock", id: "main") {
                content.frame(minWidth: 800, minHeight: 565)
            }
            .defaultSize(width: 1130, height: 780)
            .windowToolbarStyle(.unified)
            .commands {
                SidebarCommands()
                CommandGroup(replacing: .newItem) {
                    if case .success(let model) = workspace {
                        Button("New Deck…") { model.sheet = .deck(nil) }
                            .keyboardShortcut("n", modifiers: [.command, .shift])
                            .disabled(model.isPresenting)
                        if DeckComposer.isSupported {
                            Button("Describe a Deck…") { model.sheet = .composer }
                                .keyboardShortcut("n", modifiers: [.command, .option])
                                .disabled(model.isPresenting)
                        }
                        Button("New Card…") {
                            if let deck = model.selected?.deck ?? model.decks.first?.deck {
                                model.newCard(in: deck, category: scope?.category)
                            }
                        }
                        .keyboardShortcut("n").disabled(model.decks.isEmpty || model.isPresenting)
                        Divider()
                        Button("Import…") { model.chooseFile() }.keyboardShortcut("i").disabled(model.isPresenting)
                        if model.pendingDrafts > 0 {
                            Button("Shared Drafts (\(model.pendingDrafts))…") { model.sheet = .drafts }
                                .disabled(model.isPresenting)
                        }
                        Button("Export Deck…") { if let deck = model.selected?.deck { model.export(deck) } }
                            .disabled((model.selected?.total ?? 0) == 0 || model.isPresenting).keyboardShortcut(
                                "e", modifiers: [.command, .shift])
                    }
                }
                CommandGroup(replacing: .appSettings) {
                    if case .success(let model) = workspace {
                        Button("Settings…") { model.sheet = .settings }.keyboardShortcut(",")
                            .disabled(model.isPresenting)
                    }
                }
                if case .success(let model) = workspace { StudyCommands(model: model) }
            }
        #else
            WindowGroup { content }
        #endif
    }

    @ViewBuilder var content: some View {
        switch workspace {
        case .success(let model):
            RootView(model: model).environment(model).studyIntegration(workspace: model)
                #if DEBUG
                    .preferredColorScheme(CommandLine.arguments.contains("--demo-light") ? .light : nil)
                #endif
        case .failure(let error):
            ContentUnavailableView(
                "Can’t Open Library", systemImage: "externaldrive.badge.exclamationmark",
                description: Text(error.localizedDescription))
        }
    }
}

struct RootView: View {
    @Bindable var model: Workspace
    @Environment(\.scenePhase) private var phase

    var body: some View {
        navigation
            .studyPresentation(item: $model.studySession, onDismiss: model.refresh) { StudyView(session: $0) }
            .sheet(item: $model.sheet, onDismiss: { model.refresh() }) { sheet in
                switch sheet {
                case .deck(let deck): DeckEditor(deck: deck)
                case .composer: DeckComposerView()
                case .card(let card):
                    if let deck = model.summary(card.deckID)?.deck, card.formula != nil {
                        FormulaEditor(deck: deck, existing: card, category: card.category)
                    } else if let deck = model.summary(card.deckID)?.deck, card.occlusion != nil {
                        DiagramEditor(deck: deck, existing: card, category: card.category)
                    } else {
                        CardEditor(card: card)
                    }
                case .diagram(let deck, let category): DiagramEditor(deck: deck, existing: nil, category: category)
                case .formula(let deck, let category): FormulaEditor(deck: deck, existing: nil, category: category)
                case .tools(let deck, let entry): StudyTools(deck: deck, entry: entry)
                case .drafts: SharedDraftInboxView()
                case .importing(let source): ImportFlow(source: source)
                case .exporting(let deck): ExportDeckView(deck: deck)
                case .settings: SettingsView()
                case .categorize(let deck, let ids): CategoryEditor(deck: deck, initial: ids)
                }
            }
            .alert(item: $model.message) { item in
                Alert(title: Text(item.title), message: Text(item.body))
            }
            .alert(
                "Delete", isPresented: Binding(get: { model.removal != nil }, set: { if !$0 { model.removal = nil } }),
                presenting: model.removal
            ) { item in
                Button("Delete", role: .destructive) { model.remove(item) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text($0.title)
            }
            .onOpenURL { url in
                if url.scheme == "cardstock", url.host == "review" {
                    StudyRequests.shared.open(.review)
                } else if url.isFileURL {
                    model.importFile(url)
                }
            }
            #if DEBUG && CLOUDKIT
                .task {
                    guard CommandLine.arguments.contains("--verify-cloud") else { return }
                    do {
                        try await CloudCheck.run()
                        model.message = Message(
                            title: "CloudKit check passed",
                            body:
                                "Verified cards, media, diagrams, formulas, study results, exam plans and notes between two temporary libraries, including deletion and replacement. Test zone removed."
                        )
                    } catch { model.report(error) }
                }
            #endif
            .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
                if phase == .active { Task { await model.sync() } }
            }
            .task(id: phase) {
                if phase == .background {
                    await model.sync(background: true)
                    return
                }
                guard phase == .active else { return }
                model.refresh()
                await model.sync()
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    await model.poll()
                }
            }
    }

    @ViewBuilder private var navigation: some View {
        #if os(macOS)
            NavigationSplitView {
                Sidebar(model: model).navigationSplitViewColumnWidth(min: 185, ideal: 218, max: 300)
            } detail: {
                Destination(page: model.current)
                    // Keep the deck toolbar alive across sidebar selections.
                    .id(model.current.deckID == nil ? model.current : nil)
                    .onChange(of: model.page) { model.query = "" }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first, url.isFileURL else { return false }
                model.importFile(url)
                return true
            }
        #else
            MobileTabs(model: model)
        #endif
    }
}

#if os(macOS)
    private struct SidebarDeckIcon: View {
        let deck: Deck
        @Environment(\.backgroundProminence) private var prominence

        var body: some View {
            Image(systemName: deck.coverIcon.symbol)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(prominence == .increased ? Color.white : deck.theme.accent)
        }
    }

    struct Sidebar: View {
        @Bindable var model: Workspace

        var body: some View {
            List(selection: $model.page) {
                Section("Library") {
                    Label("All Decks", systemImage: "square.grid.2x2").tag(Page.library)
                    Label("Due Today", systemImage: "calendar").badge(model.due).tag(Page.today)
                    Label("Starred", systemImage: "star").tag(Page.starred)
                    Label("Question Banks", systemImage: "tray.2").tag(Page.banks)
                    Label("Progress", systemImage: "chart.bar").tag(Page.activity)
                }
                Section("Decks") {
                    ForEach(model.decks) { summary in
                        Label {
                            Text(summary.deck.name).lineLimit(1)
                        } icon: {
                            SidebarDeckIcon(deck: summary.deck)
                        }
                        .tag(Page.deck(summary.id))
                        .contextMenu { DeckActions(summary: summary) }
                    }
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Button {
                        model.sheet = .deck(nil)
                    } label: {
                        Label("New Deck", systemImage: "plus.circle")
                    }
                    Spacer()
                    Button {
                        model.sheet = .settings
                    } label: {
                        Image(systemName: model.syncIssue != nil ? "icloud.slash" : "gearshape")
                    }.help("Settings")
                }.buttonStyle(.plain).padding(.horizontal, 18).padding(.bottom, 16)
            }
        }
    }
#endif

struct Destination: View {
    @Environment(Workspace.self) private var model
    let page: Page

    var body: some View {
        switch page {
        case .library, .banks: LibraryView(banksOnly: page == .banks)
        case .activity: ProgressDashboard().navigationTitle("Progress")
        case .today, .starred, .deck: BrowserView(page: page)
        }
    }
}

struct DeckActions: View {
    @Environment(Workspace.self) private var model
    let summary: DeckSummary
    var category: String? = nil
    var body: some View {
        Button("Study Tools…", systemImage: "graduationcap") { model.sheet = .tools(summary.deck, .overview) }
            .disabled(summary.total == 0)
        Divider()
        Button("Add Card…", systemImage: "plus") { model.newCard(in: summary.deck, category: category) }
        Menu("More Card Types", systemImage: "rectangle.stack.badge.plus") {
            Button("Image Occlusion…", systemImage: "rectangle.dashed") {
                model.sheet = .diagram(summary.deck, category)
            }
            Button("Randomized Formula…", systemImage: "function") { model.sheet = .formula(summary.deck, category) }
        }
        Divider()
        Button("Edit Deck…", systemImage: "pencil") { model.sheet = .deck(summary.deck) }
        Button("Categorize Cards…", systemImage: "tag") { model.sheet = .categorize(summary.deck, []) }
            .disabled(summary.total == 0)
        Button("Export Deck…", systemImage: "square.and.arrow.up") { model.export(summary.deck) }
            .disabled(summary.total == 0)
        Divider()
        Button("Delete Deck…", systemImage: "trash", role: .destructive) { model.removal = .deck(summary.deck) }
    }
}
