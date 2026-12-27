import CardKit
import SwiftUI

struct LibraryView: View {
    @Environment(Workspace.self) private var model
    @AppStorage("listStyle") private var listStyle = false
    @AppStorage("sortBy") private var sortBy = "recent"
    let banksOnly: Bool

    private var results: [DeckSummary] {
        var rows = banksOnly ? model.banks : model.decks
        if !model.query.isEmpty {
            rows = rows.filter { $0.deck.name.localizedCaseInsensitiveContains(model.query) }
        }
        if sortBy == "name" { rows.sort { $0.deck.name.localizedStandardCompare($1.deck.name) == .orderedAscending } }
        if sortBy == "due" { rows.sort { $0.due > $1.due } }
        return rows
    }

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if results.isEmpty {
                    empty.padding(.top, 64)
                } else {
                    header
                    if listStyle {
                        LazyVStack(spacing: 0) {
                            ForEach(results) { summary in
                                deckRow(summary, grid: false)
                                Divider()
                            }
                        }
                    } else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: gridGap) {
                            ForEach(results) { summary in deckRow(summary, grid: true) }
                        }
                    }
                }
            }
            .padding(.horizontal, inset)
            .padding(.bottom, 40)
            .frame(maxWidth: 1450)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(banksOnly ? "Question Banks" : "All Decks")
        #if os(macOS)
            .navigationSubtitle(
                model.windowSubtitle("\(results.count) decks · \(results.reduce(0) { $0 + $1.total }) cards"))
        #endif
        .toolbar {
            #if os(macOS)
                ToolbarItemGroup {
                    Button {
                        listStyle.toggle()
                    } label: {
                        Label(
                            listStyle ? "Show Stacks" : "Show List",
                            systemImage: listStyle ? "square.grid.2x2" : "list.bullet")
                    }
                    .help(listStyle ? "Show Stacks" : "Show List")
                    Menu {
                        sortMenu
                    } label: {
                        Label("Sort", systemImage: "arrow.up.arrow.down")
                    }
                    .help("Sort decks")
                }
                ToolbarSpacer(.fixed)
                ToolbarItemGroup {
                    Button {
                        model.chooseFile()
                    } label: {
                        Label("Import", systemImage: "square.and.arrow.down")
                    }
                    .help("Import Anki or text file")
                    if DeckComposer.isSupported {
                        Button {
                            model.sheet = .composer
                        } label: {
                            Label("Describe a Deck", systemImage: "sparkles")
                        }
                        .help("Describe a deck for Apple Intelligence to write")
                    }
                    Button {
                        model.sheet = .deck(nil)
                    } label: {
                        Label("New Deck", systemImage: "plus")
                    }
                    .help("New Deck")
                }
            #else
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if !banksOnly {
                            Section {
                                Button("Due Today", systemImage: "calendar") { model.navigate(.today) }
                                Button("Starred", systemImage: "star") { model.navigate(.starred) }
                                Button("Question Banks", systemImage: "tray.2") { model.navigate(.banks) }
                            }
                        }
                        Section {
                            Button(
                                listStyle ? "Show Stacks" : "Show List",
                                systemImage: listStyle ? "square.grid.2x2" : "list.bullet"
                            ) { listStyle.toggle() }
                            Menu("Sort", systemImage: "arrow.up.arrow.down") { sortMenu }
                        }
                        Button("Settings", systemImage: "gearshape") { model.sheet = .settings }
                    } label: {
                        Label("More", systemImage: "ellipsis")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("New Deck", systemImage: "rectangle.stack.badge.plus") { model.sheet = .deck(nil) }
                        if DeckComposer.isSupported {
                            Button("Describe a Deck", systemImage: "sparkles") { model.sheet = .composer }
                        }
                        Button("Import", systemImage: "square.and.arrow.down") { model.chooseFile() }
                        if model.pendingDrafts > 0 {
                            Button("Shared Drafts (\(model.pendingDrafts))", systemImage: "tray") {
                                model.sheet = .drafts
                            }
                        }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                }
            #endif
        }
        #if os(macOS)
            .searchable(text: $model.query, prompt: "Search decks")
        #endif
    }

    @ViewBuilder var header: some View {
        #if os(iOS)
            if !banksOnly && model.query.isEmpty && model.due > 0 {
                HStack {
                    Text("\(model.due) due today").foregroundStyle(.secondary)
                    Spacer()
                    Button("Review", systemImage: "play.fill") { model.start(.review, filter: .due) }
                        .buttonStyle(.borderedProminent)
                }.padding(.bottom, 20).padding(.top, 6)
            } else {
                Color.clear.frame(height: 14)
            }
        #else
            HStack(spacing: 10) {
                if banksOnly {
                    Text("Draw random questions from any bank in a quiz or through MCP.")
                        .foregroundStyle(.secondary)
                } else if !model.query.isEmpty {
                    Text("Search Results").font(.headline)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Today").font(.title.bold())
                        Text(
                            DeckSummary.studyLabel(due: model.due, unseen: model.ready - model.due)
                        )
                        .foregroundStyle(.secondary)
                        .font(.callout)
                    }
                    Spacer()
                    if model.ready > 0 {
                        Button {
                            model.start(.review)
                        } label: {
                            Label("Review All", systemImage: "play.fill")
                                .fontWeight(.medium)
                                .padding(.horizontal, 4)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    }
                }
            }
            .padding(.top, inset * 0.6)
            .padding(.bottom, inset * 0.86)
        #endif
    }

    @ViewBuilder var empty: some View {
        if !model.query.isEmpty {
            ContentUnavailableView.search(text: model.query)
        } else {
            ContentUnavailableView {
                Label(banksOnly ? "No Question Banks" : "Your Library", systemImage: "rectangle.stack")
            } description: {
                Text(
                    banksOnly
                        ? "Turn on Question Bank in Edit Deck or create a new bank."
                        : "Create a deck or bring over your cards from Anki.")
            } actions: {
                Button(banksOnly ? "New Question Bank" : "New Deck") { model.sheet = .deck(nil) }
                if !banksOnly {
                    if DeckComposer.isSupported { Button("Describe a Deck…") { model.sheet = .composer } }
                    Button("Import…") { model.chooseFile() }
                }
            }
        }
    }

    var sortMenu: some View {
        Picker("Sort by", selection: $sortBy) {
            Text("Date Added").tag("recent")
            Text("Name").tag("name")
            Text("Due Count").tag("due")
        }
    }

    private func deckRow(_ summary: DeckSummary, grid: Bool) -> some View {
        Button {
            model.navigate(.deck(summary.id))
        } label: {
            let layout =
                grid ? AnyLayout(VStackLayout(alignment: .leading, spacing: 13)) : AnyLayout(HStackLayout(spacing: 16))
            layout {
                DeckStack(summary: summary)
                    .frame(width: grid ? nil : 76)
                HStack(spacing: 5) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(summary.deck.name).font(.headline)
                            .lineLimit(1).truncationMode(.tail)
                        HStack(spacing: 5) {
                            Text("\(summary.total) \(summary.total == 1 ? "card" : "cards")")
                            #if os(iOS)
                                if summary.due > 0 { Text("· \(summary.due) due") }
                            #else
                                if summary.total > 0 {
                                    Text("·")
                                    Text(DeckSummary.studyLabel(due: summary.due, unseen: summary.unseen))
                                }
                            #endif
                        }
                        .foregroundStyle(.secondary).font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 0)
                    if summary.deck.isBank {
                        Image(systemName: "tray.2").font(.callout)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Question bank")
                    }
                    if !grid { Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
                }
                .padding(.horizontal, grid ? 3 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(DeckStackButtonStyle())
        .padding(.vertical, grid ? 0 : 13)
        .contextMenu { DeckActions(summary: summary) }
        .accessibilityElement(children: .combine)
    }

    #if os(macOS)
        private var inset: CGFloat { 34 }
        private var gridGap: CGFloat { 34 }
        private var columns: [GridItem] { [GridItem(.adaptive(minimum: 215, maximum: 340), spacing: 28)] }
    #else
        private var inset: CGFloat { 20 }
        private var gridGap: CGFloat { 25 }
        private var columns: [GridItem] {
            [GridItem(.adaptive(minimum: 150, maximum: 280), spacing: 16, alignment: .topLeading)]
        }
    #endif
}
