import CardKit
import SwiftUI

struct BrowserView: View {
    @Environment(Workspace.self) private var model
    let page: Page
    @State private var items: [StudyItem] = []
    @State private var more = false
    @State private var filter = CardFilter.all
    @State private var search = ""
    @State private var shown = 100
    @State private var category: String?
    @State private var categories: [String] = []
    @State private var progress = false
    @State private var hasReady = false
    @State private var plan: ExamPlan?
    private let report: DeckReport?

    init(page: Page, report: DeckReport? = nil) {
        self.page = page
        self.report = report
        _progress = State(initialValue: report != nil)
    }

    private var summary: DeckSummary? { model.summary(page.deckID) }
    private var title: String { summary?.deck.name ?? (page == .starred ? "Starred" : "Due Today") }
    private var total: Int { summary?.total ?? (page == .starred ? model.stars : model.due) }
    private var effective: CardFilter { page == .starred ? .starred : page == .today ? .due : filter }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
                if let summary {
                    // Keep both views mounted to preserve scroll positions and avoid
                    // reloading the library and rebuilding the table on every switch.
                    ZStack {
                        if total > 0 {
                            dashboard(summary)
                                .id(page)
                                .opacity(progress ? 1 : 0)
                                .disabled(!progress)
                                .allowsHitTesting(progress)
                                .accessibilityHidden(!progress)
                        }
                        cardList
                            .opacity(progress ? 0 : 1)
                            .disabled(progress)
                            .allowsHitTesting(!progress)
                            .accessibilityHidden(progress)
                    }
                    .transaction(value: progress) { $0.animation = nil }
                    .onChange(of: page) {
                        progress = false
                        filter = .all
                        search = ""
                        category = nil
                        shown = 100
                        load()
                    }
                    .onChange(of: total) { if total == 0 { progress = false } }
                    .background { MacDeckBackground(theme: summary.deck.theme) }
                    .toolbar(removing: .title)
                } else {
                    cardList
                }
            #else
                if let summary, total > 0, progress { dashboard(summary) } else { cardList }
            #endif
        }

        #if DEBUG
            .onAppear {
                if let id = page.deckID, model.initialDemoReport == id {
                    model.initialDemoReport = nil
                    progress = true
                }
            }
        #endif
        #if os(macOS)
            // Both tabs share one toolbar, independent of the active scroll view.
            .toolbarBackgroundVisibility(summary == nil ? .visible : .hidden, for: .windowToolbar)
            .searchable(text: $search, prompt: "Search cards and tags")
            .onChange(of: search) {
                if !search.isEmpty { progress = false }
            }
            .navigationTitle(title)
            .navigationSubtitle(model.windowSubtitle("\(total) \(total == 1 ? "card" : "cards")"))
        #else
            .navigationTitle(summary == nil || progress ? title : "")
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if let summary {
                #if os(iOS)
                    if progress && total > 0 {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Cards", systemImage: "rectangle.stack") { progress = false }
                        }
                    }
                #else
                    if total > 0 {
                        ToolbarItem(placement: .principal) {
                            DeckViewPicker(progress: $progress)
                        }
                    }
                #endif
                ToolbarItemGroup {
                    #if os(macOS)
                        if total > 0 { cardFilters }
                    #endif
                    Menu {
                        DeckActions(summary: summary, category: progress ? nil : category)
                    } label: {
                        #if os(iOS)
                            Label("Deck Options", systemImage: "ellipsis")
                        #else
                            Label("Deck Options", systemImage: "ellipsis.circle")
                        #endif
                    }
                    #if os(macOS)
                        Button {
                            model.newCard(in: summary.deck, category: progress ? nil : category)
                        } label: {
                            Label("Add Card", systemImage: "plus")
                        }
                        .help("Add Card")
                    #endif
                }
            }
        }
    }

    private func dashboard(_ deck: DeckSummary) -> some View {
        ProgressDashboard(deckID: deck.id, initial: report) { chosen in
            category = chosen
            filter = .all
            search = ""
            progress = false
        }
    }

    var cardList: some View {
        VStack(spacing: 0) {
            #if os(macOS)
                if let summary {
                    GeometryReader { proxy in
                        let layout = MacDeckLayout(size: proxy.size)
                        VStack(spacing: 0) {
                            MacDeckHeader(
                                summary: summary, layout: layout, status: deckStatus(summary),
                                hasReady: hasReady, hasCards: !items.isEmpty, study: study
                            )
                            examBanner
                            if total > 0 {
                                macRows.id(page)
                                    .padding(.horizontal, max(0, layout.margin - 14))
                            } else {
                                Spacer()
                            }
                        }
                    }
                    .frame(maxWidth: 1400)
                    .frame(maxWidth: .infinity)
                } else {
                    if total > 0 {
                        HStack(spacing: 8) { studyButtons }
                            .controlSize(.large)
                            .disabled(items.isEmpty)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(24)
                        Divider()
                    }
                    macRows
                }
            #else
                if let summary {
                    GeometryReader { geometry in
                        let size = min(geometry.size.width * 0.8, geometry.size.height * 0.42)
                        let top = geometry.safeAreaInsets.top
                        List {
                            Group {
                                deckHeader(summary, coverHeight: top + size)
                                    .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                                examBanner.listRowInsets(EdgeInsets())
                                if items.isEmpty { empty.listRowSeparator(.hidden) }
                                cardRows
                            }
                            .listRowBackground(Color.clear)
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .modifier(ScrollingCover(deck: summary.deck, top: top, size: size))
                        .ignoresSafeArea(.container, edges: .top)
                    }
                } else if items.isEmpty {
                    empty
                } else {
                    HStack {
                        Text("\(total) \(total == 1 ? "card" : "cards")").font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        studyMenu.buttonStyle(.borderedProminent)
                    }.padding(.horizontal, 20).padding(.bottom, 14)
                    Divider()
                    List { cardRows }.listStyle(.plain)
                }
            #endif
        }
        #if os(macOS)
            .focusedSceneValue(
                \.studyScope, progress ? nil : StudyScope(category: category, hasReady: hasReady, hasCards: !items.isEmpty, start: study)
            )
        #endif
        .onChange(of: category) {
            shown = 100
            load()
        }
        .onAppear { load() }
        .onChange(of: model.revision) { load() }
        .onChange(of: filter) {
            shown = 100
            load()
        }
        .task(id: search) {
            if !search.isEmpty { do { try await Task.sleep(for: .milliseconds(150)) } catch { return } }
            shown = 100
            load()
        }
    }

    private func study(_ mode: StudyMode) {
        model.start(mode, deckID: page.deckID, filter: effective, category: category, search: search)
    }

    @ViewBuilder private var examBanner: some View {
        if let plan, let deck = summary?.deck, plan.daysLeft() > 0 {
            Button {
                model.sheet = .tools(deck, .exam)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "calendar")
                    Text("Exam · \(plan.target().formatted(.dateTime.month().day()))").fontWeight(.medium)
                    Spacer()
                    Text("Today’s Plan")
                    Image(systemName: "chevron.right").font(.caption)
                }.font(.subheadline).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.tint)
                .padding(.horizontal, 22).padding(.vertical, 8)
        }
    }
    #if os(iOS)
        @ViewBuilder private var cardRows: some View {
            ForEach(items) { item in
                Button {
                    model.sheet = .card(item.card)
                } label: {
                    MobileCardLabel(card: item.card)
                }
                .buttonStyle(.plain)
                .swipeActions {
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        model.removal = .card(item.card)
                    }
                    Button("Star", systemImage: item.card.starred ? "star.slash" : "star") {
                        model.toggleStar(item.card)
                    }.tint(.orange)
                }
                .contextMenu {
                    Button(item.card.starred ? "Unstar" : "Star", systemImage: "star") {
                        model.toggleStar(item.card)
                    }
                    Button("Delete…", systemImage: "trash", role: .destructive) {
                        model.removal = .card(item.card)
                    }
                }
            }
            if more { Button("Show More Cards") { loadMore() } }
        }

        private var studyMenu: some View {
            Menu {
                Button("Review", systemImage: "calendar") { study(.review) }.disabled(!hasReady)
                Button("Practice", systemImage: "rectangle.on.rectangle") { study(.practice) }
                Button("Quiz", systemImage: "checklist") { study(.quiz) }
                Button("Write", systemImage: "pencil.line") { study(.write) }
                if let summary {
                    Divider()
                    Button("Study Tools", systemImage: "graduationcap") {
                        model.sheet = .tools(summary.deck, .overview)
                    }
                }
            } label: {
                if summary != nil {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                        Text("Study")
                    }
                    .font(.headline)
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .frame(minWidth: 116)
                } else {
                    HStack(spacing: 8) {
                        Text("Study").fontWeight(.medium)
                        Image(systemName: "chevron.down").font(.caption.bold())
                    }.padding(.horizontal, 4)
                }
            }
            .disabled(items.isEmpty)
            .accessibilityLabel("Study")
        }

        private func deckHeader(_ summary: DeckSummary, coverHeight: CGFloat) -> some View {
            let filtered = filter != .all || category != nil
            return VStack(spacing: 0) {
                Color.clear.frame(height: coverHeight)
                Text(title).font(.title2.bold()).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(filterTitle(summary)).font(.subheadline).foregroundStyle(.primary.opacity(0.75))
                    .multilineTextAlignment(.center).padding(.top, 4)
                if total > 0 {
                    HStack(spacing: 14) {
                        Menu {
                            Picker("Show", selection: $filter) {
                                Text("All Cards").tag(CardFilter.all)
                                Text("Due").tag(CardFilter.due)
                                Text("New").tag(CardFilter.unseen)
                                Text("Starred").tag(CardFilter.starred)
                            }
                            Menu("Category", systemImage: "tag") {
                                Picker("Category", selection: $category) {
                                    Text("All Categories").tag(String?.none)
                                    ForEach(categories, id: \.self) { value in
                                        Text(value.isEmpty ? "Uncategorized" : value).tag(Optional(value))
                                    }
                                }.pickerStyle(.inline)
                            }
                            if filter != .all || category != nil {
                                Button("Clear Filters", systemImage: "xmark") {
                                    category = nil
                                    filter = .all
                                }
                            }
                        } label: {
                            Image(
                                systemName: filtered
                                    ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                        }
                        .accessibilityLabel("Filter cards")
                        .accessibilityValue(filterTitle(summary))
                        .buttonStyle(.glass).buttonBorderShape(.circle)
                        studyMenu.buttonStyle(.glassProminent).tint(Color.primary)
                        Button("Deck Stats", systemImage: "chart.bar") { progress = true }
                            .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle)
                    }
                    .controlSize(.large).padding(.top, 18)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }

        private func filterTitle(_ summary: DeckSummary) -> String {
            let status: String? =
                switch filter {
                case .due: "Due"
                case .unseen: "New"
                case .starred: "Starred"
                case .all: nil
                }
            let selected = [category.map { $0.isEmpty ? "Uncategorized" : $0 }, status].compactMap { $0 }
            if !selected.isEmpty { return selected.joined(separator: " · ") }
            let count = "\(summary.total) \(summary.total == 1 ? "card" : "cards")"
            return summary.due > 0 ? count + " · \(summary.due) due" : count
        }
    #else
        @ViewBuilder private var macRows: some View {
            if items.isEmpty {
                empty
            } else {
                CardTable(
                    rows: items, version: model.revision, model: model,
                    isDeck: summary != nil, showsCategory: summary == nil || hasCategories
                )
                if more { Button("Show More Cards") { loadMore() }.padding(10) }
            }
        }

        private var filtered: Bool { category != nil || filter != .all }
        private var hasCategories: Bool { categories.contains { !$0.isEmpty } }

        private func deckStatus(_ summary: DeckSummary) -> String {
            var parts: [String] = []
            if filtered || !search.isEmpty {
                if let category { parts.append(category.isEmpty ? "Uncategorized" : category) }
                switch filter {
                case .all: break
                case .due: parts.append("Due")
                case .unseen: parts.append("New")
                case .starred: parts.append("Starred")
                }
                parts.append("\(items.count)\(more ? "+" : "") \(items.count == 1 ? "match" : "matches")")
            } else {
                if summary.deck.isBank { parts.append("Question Bank") }
                parts.append("\(total) \(total == 1 ? "card" : "cards")")
                if total > 0 { parts.append(DeckSummary.studyLabel(due: summary.due, unseen: summary.unseen)) }
            }
            return parts.joined(separator: " · ")
        }

        private var cardFilters: some View {
            Menu {
                Picker("Show", selection: $filter) {
                    Text("All Cards").tag(CardFilter.all)
                    Text("Due").tag(CardFilter.due)
                    Text("New").tag(CardFilter.unseen)
                    Text("Starred").tag(CardFilter.starred)
                }
                .pickerStyle(.inline)
                if hasCategories {
                    Menu("Category", systemImage: "tag") {
                        Picker("Category", selection: $category) {
                            Text("All Categories").tag(String?.none)
                            ForEach(categories, id: \.self) { value in
                                Text(value.isEmpty ? "Uncategorized" : value).tag(Optional(value))
                            }
                        }.pickerStyle(.inline)
                    }
                }
                if filtered {
                    Divider()
                    Button("Clear Filters") {
                        category = nil
                        filter = .all
                    }
                }
            } label: {
                Label("Filter Cards", systemImage: filtered
                    ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
            }
            .menuIndicator(.hidden)
            .help("Filter cards by status or category")
            .onChange(of: category) { progress = false }
            .onChange(of: filter) { progress = false }
        }

        @ViewBuilder private var studyButtons: some View {
            if hasReady {
                Button("Review") { study(.review) }.buttonStyle(.borderedProminent)
            }
            Button("Practice") { study(.practice) }.buttonStyle(.bordered)
            Button("Quiz") { study(.quiz) }.buttonStyle(.bordered)
            Button("Write") { study(.write) }.buttonStyle(.bordered)
        }
    #endif

    var empty: some View {
        ContentUnavailableView {
            Label(
                total > 0 ? "No Matching Cards" : (page == .today ? "All Caught Up" : "No Cards Yet"),
                systemImage: page == .today ? "checkmark.circle" : "rectangle.stack")
        } description: {
            if total > 0 {
                Text("Try another filter or search term.")
            } else if page == .starred {
                Text("Star a card to keep it here for extra practice.")
            } else if page == .today {
                Text("Come back when more cards are due.")
            }
        } actions: {
            if let deck = summary?.deck { Button("Add Card") { model.newCard(in: deck, category: category) } }
        }
    }

    private func loadMore() {
        shown += 100
        load()
    }

    private func load() {
        do {
            if let id = page.deckID {
                plan = try model.library.exam(in: id)
                categories = try model.library.categories(in: id)
                if let category, !categories.contains(category) { self.category = nil }
            }
            let rows = try model.library.items(
                deckID: page.deckID, filter: effective, search: search, category: category, limit: shown + 1)
            items = Array(rows.prefix(shown))
            more = rows.count > shown
            hasReady = rows.contains(where: \.isReady)
            if more && !hasReady {
                hasReady = try !model.library.items(
                    deckID: page.deckID, filter: effective, search: search, category: category, limit: 1,
                    readyOnly: true
                ).isEmpty
            }
        } catch { model.report(error) }
    }
}

extension StudyItem {
    var status: String {
        guard let schedule else { return "—" }
        if isDue { return "Due" }
        return schedule.due.formatted(.relative(presentation: .numeric))
    }
}

extension DeckSummary {
    static func studyLabel(due: Int, unseen: Int) -> String {
        if due > 0 { return unseen > 0 ? "\(due) due · \(unseen) new" : "\(due) due" }
        return unseen > 0 ? "\(unseen) new" : "Caught up"
    }
}

#if os(iOS)
    private struct ScrollingCover: ViewModifier {
        let deck: Deck
        let top: CGFloat
        let size: CGFloat
        @Environment(\.colorScheme) private var scheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorSchemeContrast) private var contrast
        @State private var offset: CGFloat = 0

        func body(content: Content) -> some View {
            // Carry the fade behind the title while keeping the artwork in place.
            let height = top + size + min(88, size * 0.28)
            let theme = deck.theme
            let dark = scheme == .dark
            let high = contrast == .increased
            let surface =
                dark
                ? theme.ink.mix(with: .black, by: high ? 0.72 : 0.42)
                : theme.paper.mix(with: .white, by: high ? 0.9 : 0.72)
            let pull = max(0, -offset)
            let collapse = max(0, offset)
            let fadeDistance = max(1, size * 0.82)
            let progress = min(1, collapse / fadeDistance)
            content
                .onScrollGeometryChange(for: CGFloat.self) { scroll in
                    min(fadeDistance, scroll.contentOffset.y + scroll.contentInsets.top)
                } action: { _, value in
                    offset = value
                }
                .background(alignment: .top) {
                    if progress < 1 {
                        theme.paper
                            .overlay(alignment: .top) {
                                DeckIllustration(theme: theme, icon: deck.coverIcon)
                                    .frame(width: size, height: size)
                                    .scaleEffect(reduceMotion ? 1 : 1 + min(0.4, pull / max(size, 1)))
                                    .blur(radius: reduceMotion ? 0 : 13 * progress)
                                    .offset(
                                        y: top - size * 0.045 - collapse * (reduceMotion ? 1 : 0.58) + pull
                                            * (reduceMotion ? 1 : 0.5))
                            }
                            .mask(
                                LinearGradient(
                                    stops: [
                                        .init(color: .white, location: 0.40),
                                        .init(color: .white.opacity(0.95), location: 0.50),
                                        .init(color: .white.opacity(0.80), location: 0.60),
                                        .init(color: .white.opacity(0.55), location: 0.70),
                                        .init(color: .white.opacity(0.28), location: 0.80),
                                        .init(color: .white.opacity(0.08), location: 0.90),
                                        .init(color: .clear, location: 1),
                                    ], startPoint: .top, endPoint: .bottom)
                            )
                            .opacity(1 - progress * progress)
                            .frame(height: max(0, height - offset))
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                }
                .background(surface)
        }
    }

    struct MobileCardLabel: View {
        let card: Flashcard

        var body: some View {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    MathText(
                        card.questionPreview, size: 17,
                        compact: true
                    )
                    .font(.body.weight(.medium)).lineLimit(2)
                    MathText(
                        card.answerPreview, size: 18, inlineSize: 16, compact: true
                    )
                    .font(.subheadline)
                    .foregroundStyle(
                        MathMarkup(card.back).hasMath ? Color.primary : Color.primary.opacity(0.72)
                    )
                    .lineLimit(2)
                }
                Spacer()
                if card.starred { Image(systemName: "star.fill").foregroundStyle(.orange) }
            }.padding(.vertical, 4).contentShape(Rectangle())
        }
    }
#endif
