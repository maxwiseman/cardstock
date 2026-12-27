#if os(iOS)
    import CardKit
    import SwiftUI

    struct MobileTabs: View {
        @Bindable var model: Workspace
        @State private var text = ""

        var body: some View {
            TabView(selection: $model.tab) {
                Tab("Library", systemImage: "rectangle.stack.fill", value: LibraryTab.library) {
                    NavigationStack(path: $model.path) {
                        LibraryView(banksOnly: false)
                            .navigationDestination(for: Page.self) { page in Destination(page: page) }
                    }
                }
                Tab("Progress", systemImage: "chart.bar.fill", value: LibraryTab.progress) {
                    NavigationStack(path: $model.reports) {
                        ProgressDashboard()
                            .navigationTitle("Progress")
                            .navigationDestination(for: DeckReport.self) { report in
                                BrowserView(page: .deck(report.deckID), report: report)
                            }
                    }
                }
                Tab(value: LibraryTab.search, role: .search) {
                    NavigationStack {
                        MobileSearch(text: text)
                            .navigationTitle("Search")
                            .navigationBarTitleDisplayMode(.inline)
                    }
                    .searchable(text: $text, prompt: "Decks, cards, and tags")
                }
            }
            .tabViewSearchActivation(.searchTabSelection)
            .onChange(of: model.tab) { if model.tab != .search { text = "" } }
        }
    }

    private struct MobileSearch: View {
        @Environment(Workspace.self) private var model
        let text: String
        @State private var everywhere = false
        @State private var reader = SearchReader()
        @State private var loadedKey: Key?
        @State private var loadedCards: [StudyItem] = []
        @State private var more = false
        @State private var loading = false
        @State private var hasReview = false
        @State private var preparing: StudyMode?
        @State private var offset = 0

        private var key: Key { Key(scope: scope, query: query, revision: model.revision) }
        private var cards: [StudyItem] { loadedKey == key ? loadedCards : [] }

        private var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        private var scope: Page { everywhere ? .library : model.current }

        private var scopeName: String? {
            switch model.current {
            case .deck: "This Deck"
            case .today: "Due Today"
            case .banks: "Banks"
            case .starred: "Starred"
            case .activity, .library: nil
            }
        }

        private var filter: CardFilter {
            switch scope {
            case .today: .due
            case .starred: .starred
            default: .all
            }
        }

        private var decks: [DeckSummary] {
            guard scope == .library || scope == .activity || scope == .banks else { return [] }
            let candidates = scope == .banks ? model.banks : model.decks
            return query.isEmpty ? candidates : candidates.filter { $0.deck.name.localizedStandardContains(query) }
        }

        var body: some View {
            VStack(spacing: 0) {
                if let scopeName {
                    Picker("Search in", selection: $everywhere) {
                        Text(scopeName).tag(false)
                        Text("All Decks").tag(true)
                    }
                    .pickerStyle(.segmented).padding(.horizontal).padding(.bottom, 8)
                }
                let results = decks
                if !results.isEmpty || !cards.isEmpty {
                    List {
                        if !results.isEmpty {
                            Section("Decks") {
                                ForEach(results) { summary in
                                    Button {
                                        model.navigate(.deck(summary.id), fromRoot: scope != .banks)
                                    } label: {
                                        HStack(spacing: 14) {
                                            DeckStack(summary: summary).frame(width: 54)
                                            Text(summary.deck.name).font(.headline).lineLimit(1)
                                            Spacer()
                                            Image(systemName: "chevron.right").font(.caption.bold())
                                                .foregroundStyle(.tertiary)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        if !cards.isEmpty {
                            Section {
                                ForEach(cards) { item in
                                    Button {
                                        model.sheet = .card(item.card)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 5) {
                                            if scope.deckID == nil {
                                                Text(model.summary(item.card.deckID)?.deck.name ?? "Card")
                                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                            }
                                            MobileCardLabel(card: item.card)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                                if more {
                                    Button("Show More Cards") { offset = cards.count }.disabled(loading)
                                }
                            } header: {
                                HStack {
                                    Text(model.summary(scope.deckID)?.deck.name ?? "Cards").lineLimit(1)
                                    Spacer()
                                    Menu {
                                        Button("Review", systemImage: "calendar") { preparing = .review }
                                            .disabled(!hasReview)
                                        Button("Practice", systemImage: "rectangle.on.rectangle") {
                                            preparing = .practice
                                        }
                                        Button("Quiz", systemImage: "list.bullet") { preparing = .quiz }
                                        Button("Write", systemImage: "pencil") { preparing = .write }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Text("Study")
                                            if preparing != nil {
                                                ProgressView().controlSize(.small)
                                            } else {
                                                Image(systemName: "chevron.down").font(.caption)
                                            }
                                        }
                                        .padding(.vertical, 8).contentShape(Rectangle())
                                    }
                                    .accessibilityLabel("Study results")
                                    .disabled(preparing != nil)
                                    .foregroundStyle(Color.accentColor)
                                    .fixedSize()
                                }
                                .textCase(nil)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollDismissesKeyboard(.interactively)
                } else if query.isEmpty {
                    ContentUnavailableView(
                        model.selected?.deck.name ?? "Search", systemImage: "magnifyingglass",
                        description: Text(
                            scope == .banks ? "Search question bank names." : "Find cards by text, category, or tag."))
                } else if loading || loadedKey != key {
                    ProgressView().frame(maxHeight: .infinity)
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
            .onChange(of: model.tab) { if model.tab != .search { everywhere = false } }
            .onChange(of: key) {
                offset = 0
                preparing = nil
            }
            .onDisappear { preparing = nil }
            .task(id: preparing) {
                if let mode = preparing { await study(mode) }
            }
            .task(id: Request(key: key, offset: offset)) { await findCards() }
        }

        private struct Key: Equatable {
            let scope: Page
            let query: String
            let revision: Int
        }

        private struct Request: Equatable {
            let key: Key
            let offset: Int
        }

        private func study(_ mode: StudyMode) async {
            let request = key
            defer { if !Task.isCancelled { preparing = nil } }
            do {
                let session = try await reader.study(
                    url: model.library.url, mode: mode, deck: request.scope.deckID, filter: filter, text: request.query)
                guard !Task.isCancelled, key == request, model.tab == .search, !model.isPresenting else { return }
                guard !session.items.isEmpty else { throw LibraryError("No matching cards are ready to study.") }
                model.studySession = session
            } catch { if !Task.isCancelled { model.report(error) } }
        }

        private func findCards() async {
            let request = key
            guard !query.isEmpty, scope != .banks else {
                loadedKey = request
                loadedCards = []
                more = false
                loading = false
                return
            }
            let start = loadedKey == request ? offset : 0
            loading = true
            do {
                if start == 0 { try await Task.sleep(for: .milliseconds(140)) }
                let matches = try await reader.page(
                    url: model.library.url, deck: request.scope.deckID, filter: filter,
                    text: request.query, offset: start)
                try Task.checkCancellation()
                guard request == key else { return }
                loadedCards = Array(loadedCards.prefix(start)) + matches.prefix(50)
                loadedKey = request
                more = matches.count > 50
                if start == 0 {
                    hasReview = matches.contains(where: \.isReady)
                    if !hasReview && more {
                        let available = try await reader.hasReview(
                            deck: request.scope.deckID, filter: filter, text: request.query)
                        try Task.checkCancellation()
                        if key == request { hasReview = available }
                    }
                }
            } catch {
                if Task.isCancelled { return }
                loadedKey = request
                loadedCards = []
                more = false
                model.report(error)
            }
            loading = false
        }
    }

    // One database connection and at most one active query, even for large banks.
    private actor SearchReader {
        private var library: Library?

        func page(url: URL, deck: String?, filter: CardFilter, text: String, offset: Int) throws -> [StudyItem] {
            try Task.checkCancellation()
            if library?.url != url { library = try Library(url: url) }
            return try library?.items(deckID: deck, filter: filter, search: text, limit: 51, offset: offset) ?? []
        }

        func hasReview(deck: String?, filter: CardFilter, text: String) throws -> Bool {
            try library?.items(deckID: deck, filter: filter, search: text, limit: 1, readyOnly: true).first != nil
        }

        // Sampling across a large bank can require scanning every match. The
        // session takes sole ownership of its connection when it leaves this actor.
        func study(url: URL, mode: StudyMode, deck: String?, filter: CardFilter, text: String) throws
            -> sending StudySession
        {
            try Task.checkCancellation()
            return try StudySession(library: Library(url: url), mode: mode, deckID: deck, filter: filter, search: text)
        }
    }
#endif
