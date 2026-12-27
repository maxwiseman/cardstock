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
            if let summary, total > 0 {
                if progress { dashboard(summary) } else { cardList }
            } else {
                cardList
            }
        }
        .navigationTitle(title)
        #if DEBUG
            .onAppear {
                if let id = page.deckID, model.initialDemoReport == id {
                    model.initialDemoReport = nil
                    progress = true
                }
            }
        #endif
        #if os(macOS)
            .navigationSubtitle(model.windowSubtitle("\(total) \(total == 1 ? "card" : "cards")"))
        #else
            .navigationBarTitleDisplayMode(summary != nil && total > 0 ? .large : .inline)
        #endif
        .toolbar {
            if let summary {
                if total > 0 {
                    ToolbarItem(placement: .principal) {
                        Picker("Deck view", selection: $progress) {
                            Text("Cards").tag(false).help("Browse cards in this deck")
                            #if os(iOS)
                                Text("Deck Stats").tag(true)
                            #else
                                Text("Progress").tag(true).help("Compare progress by category")
                            #endif
                        }
                        .labelsHidden().pickerStyle(.segmented)
                    }
                }
                ToolbarItemGroup {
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
            if total > 0 {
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
                #if os(macOS)
                    header
                    if let summary {
                        HStack {
                            Menu {
                                Button("All Categories") { category = nil }
                                ForEach(categories, id: \.self) { value in
                                    Button {
                                        category = value
                                    } label: {
                                        let title = value.isEmpty ? "Uncategorized" : value
                                        if value == category {
                                            Label(title, systemImage: "checkmark")
                                        } else {
                                            Text(title)
                                        }
                                    }
                                }
                                Divider()
                                Button("Categorize Cards…", systemImage: "tag") {
                                    model.sheet = .categorize(summary.deck, [])
                                }
                            } label: {
                                Label(
                                    category.map { $0.isEmpty ? "Uncategorized" : $0 } ?? "All Categories",
                                    systemImage: "tag"
                                )
                                .lineLimit(1)
                            }.fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Picker("Filter", selection: $filter) {
                                Text("All Cards").tag(CardFilter.all)
                                Text("Due").tag(CardFilter.due)
                                Text("New").tag(CardFilter.unseen)
                                Text("Starred").tag(CardFilter.starred)
                            }
                            .labelsHidden().pickerStyle(.menu).fixedSize()
                        }.padding(.horizontal, 22).padding(.bottom, 10)
                    }
                #else
                    mobileHeader
                #endif
                Divider()
            }
            if items.isEmpty {
                empty
            } else {
                #if os(macOS)
                    CardTable(rows: items, version: model.revision, model: model)
                    if more {
                        Button("Show More Cards") { loadMore() }.padding(10)
                    }
                #else
                    List {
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
                    }.listStyle(.plain)
                #endif
            }
        }
        #if os(macOS)
            .searchable(text: $search, prompt: "Search cards and tags")
            .focusedSceneValue(
                \.studyScope, StudyScope(category: category, hasReady: hasReady, hasCards: !items.isEmpty, start: study)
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

    #if os(iOS)
        private var mobileHeader: some View {
            HStack(spacing: 12) {
                if let summary {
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
                        HStack(spacing: 7) {
                            Image(
                                systemName: filter == .all && category == nil
                                    ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                            Text(filterTitle(summary)).font(.subheadline).lineLimit(1)
                        }.contentShape(Rectangle())
                    }
                    .tint(filter == .all && category == nil ? .secondary : Color.accentColor)
                    .accessibilityLabel("Filter cards")
                    .accessibilityValue(filterTitle(summary))
                } else {
                    Text("\(total) \(total == 1 ? "card" : "cards")").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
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
                    HStack(spacing: 8) {
                        Text("Study").fontWeight(.medium)
                        Image(systemName: "chevron.down").font(.caption.bold())
                    }.padding(.horizontal, 4)
                }
                .buttonStyle(.borderedProminent)
                .disabled(items.isEmpty)
                .accessibilityLabel("Study")
            }.padding(.horizontal, 20).padding(.top, 5).padding(.bottom, 14)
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
        private var header: some View {
            HStack(spacing: 20) {
                #if os(macOS)
                    if let summary { DeckStack(summary: summary).frame(width: 160) }
                #endif
                VStack(alignment: .leading, spacing: 14) {
                    if let summary {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(
                                category.map { $0.isEmpty ? "Uncategorized" : $0 }
                                    ?? DeckSummary.studyLabel(due: summary.due, unseen: summary.unseen)
                            )
                            .font(.title2.weight(.semibold)).lineLimit(1)
                            HStack {
                                Text(summary.deck.algorithm.label)
                                if summary.deck.isBank { Label("Question Bank", systemImage: "tray.2") }
                            }.font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { studyButtons }
                            .controlSize(.large).fixedSize()
                        HStack(spacing: 6) { studyButtons }
                            .controlSize(.regular).fixedSize()
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) { studyButtons }
                    }
                    .disabled(items.isEmpty)
                }
                Spacer(minLength: 0)
            }
            .padding(24)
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
                        MathMarkup(card.back).hasMath ? Color.primary : Color.secondary
                    )
                    .lineLimit(2)
                }
                Spacer()
                if card.starred { Image(systemName: "star.fill").foregroundStyle(.orange) }
            }.padding(.vertical, 4).contentShape(Rectangle())
        }
    }
#endif
