import CardKit
import SwiftUI

struct ExamPlanner: View {
    @Environment(Workspace.self) private var model
    let deck: Deck
    let progress: ExamProgress?
    let refresh: () -> Void
    let start: (StudyMode, [String]) -> Void
    @State private var editing = false
    @State private var date = Calendar.current.date(byAdding: .day, value: 7, to: .now) ?? Date.now
    @State private var selected = Set<String>()
    @State private var categories = [String]()
    @State private var issue: String?
    @State private var confirming = false

    var body: some View {
        Form {
            if let progress, !editing {
                active(progress)
            } else {
                Section {
                    Text(deck.name).font(.headline)
                    DatePicker(
                        "Exam date", selection: $date, in: Calendar.current.startOfDay(for: .now)...,
                        displayedComponents: .date)
                } footer: {
                    Text(
                        "Aim for two correct answers in a row per card by the end of exam day. Today’s target adapts as you study."
                    )
                }
                if !categories.isEmpty {
                    Section("Include") {
                        Button {
                            selected.removeAll()
                        } label: {
                            choice("Entire deck", selected.isEmpty)
                        }
                        .buttonStyle(.plain)
                        ForEach(categories, id: \.self) { name in
                            Button {
                                if !selected.insert(name).inserted { selected.remove(name) }
                            } label: {
                                choice(name.isEmpty ? "Uncategorized" : name, selected.contains(name))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if let issue { Text(issue).foregroundStyle(.red) }
                HStack {
                    if progress != nil {
                        Button("Cancel") { editing = false }
                    }
                    #if os(macOS)
                        Spacer()
                    #endif
                    Button(action: save) {
                        Text(progress == nil ? "Create Plan" : "Save Changes")
                            #if os(iOS)
                                .frame(maxWidth: .infinity)
                            #endif
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(categories.isEmpty)
                }
                #if os(iOS)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                #endif
            }
        }
        .formStyle(.grouped)
        .onAppear {
            do { categories = try model.library.categories(in: deck.id) } catch { issue = error.localizedDescription }
            loadPlan()
        }
        .alert("End this exam plan?", isPresented: $confirming) {
            Button("End Plan", role: .destructive) {
                do {
                    try model.library.removeExam(in: deck.id)
                    selected.removeAll()
                    refresh()
                } catch { issue = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your study history and review dates will stay in the library.")
        }
    }

    private func choice(_ title: String, _ checked: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(checked ? Color.accentColor : .secondary)
        }.contentShape(Rectangle()).accessibilityAddTraits(checked ? .isSelected : [])
    }

    @ViewBuilder private func active(_ report: ExamProgress) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Text(report.plan.target().formatted(.dateTime.month(.wide).day().year())).font(.headline)
                    Spacer()
                    Text(
                        report.days == 0
                            ? "Ended"
                            : report.days == 1
                                ? "Today" : report.days == 2 ? "Tomorrow" : "\(report.days - 1) days away"
                    )
                    .foregroundStyle(.secondary)
                }
                Text(
                    report.plan.categories.isEmpty
                        ? deck.name
                        : report.plan.categories.sorted().map { $0.isEmpty ? "Uncategorized" : $0 }.joined(
                            separator: ", ")
                )
                .font(.subheadline).foregroundStyle(.secondary)
                ProgressView(value: Double(report.earned), total: Double(max(1, report.goal)))
                    .tint(deck.theme.accent)
                Text("\(report.readyCount) of \(report.cardCount) \(report.cardCount == 1 ? "card" : "cards") ready")
                    .monospacedDigit()
            }.padding(.vertical, 6)
        } footer: {
            Text(
                "Each card needs two unassisted correct answers in a row. A miss restarts that card. Reviews, quizzes and written answers all count."
            )
        }
        if report.days > 0 {
            Section("Today") {
                if report.cardCount == 0 {
                    Text("There are no cards in these categories. Edit the plan to choose another group.")
                } else if report.todayLeft == 0 {
                    Label(
                        report.earned == report.goal ? "All cards ready" : "Daily goal reached",
                        systemImage: "checkmark.circle.fill"
                    )
                    .foregroundStyle(.green)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(
                            report.todayLeft == 1 ? "1 correct answer left" : "\(report.todayLeft) correct answers left"
                        )
                        .font(.title2.bold()).monospacedDigit()
                        Text("Next round · \(report.queue.count) \(report.queue.count == 1 ? "card" : "cards")")
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("Start Quiz") { start(.quiz, report.queue) }.buttonStyle(.borderedProminent)
                            Button("Write") { start(.write, report.queue) }.buttonStyle(.bordered)
                        }.controlSize(.large)
                    }.padding(.vertical, 6)
                }
            }
        }
        Section {
            Button("Edit Plan", systemImage: "pencil") {
                loadPlan()
                editing = true
            }
            Button("End Plan…", role: .destructive) { confirming = true }
        }
        if let issue { Text(issue).foregroundStyle(.red) }
    }

    private func loadPlan() {
        if let plan = progress?.plan {
            date = max(plan.target(), Calendar.current.startOfDay(for: .now))
            selected = plan.categories.intersection(categories)
        }
    }

    private func save() {
        do {
            let plan = ExamPlan(
                deckID: deck.id, target: date, categories: selected, started: progress?.plan.started ?? .now)
            try model.library.saveExam(plan)
            issue = nil
            editing = false
            refresh()
        } catch { issue = error.localizedDescription }
    }
}

struct PairPractice: View {
    @Environment(Workspace.self) private var model
    let pairs: [ConfusedPair]
    let start: (ConfusedPair) -> Void
    @State private var shown = 20

    var body: some View {
        if pairs.isEmpty {
            ContentUnavailableView(
                "No Repeated Mix-ups", systemImage: "rectangle.split.2x1",
                description: Text(
                    "When your answer matches another card at least twice in 30 days, compare the pair here."))
        } else {
            Form {
                ForEach(pairs.prefix(shown)) { pair in
                    if let a = try? model.library.card(pair.first), let b = try? model.library.card(pair.second) {
                        Section {
                            comparison(a)
                            comparison(b)
                            if a.formula == nil && b.formula == nil && a.back != b.back && !a.back.isEmpty
                                && !b.back.isEmpty
                            {
                                Button("Quiz This Pair", systemImage: "play.circle") { start(pair) }
                            }
                        } header: {
                            Text("\(pair.count) mix-ups · \(pair.latest.formatted(.relative(presentation:.numeric)))")
                        }
                    }
                }
                if shown < pairs.count { Button("Show More") { shown += 20 } }
            }.formStyle(.grouped)
        }
    }

    private func comparison(_ card: Flashcard) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            MathText(card.questionPreview).font(.headline)
            MathText(card.back)
        }.padding(.vertical, 5)
    }
}

struct Notebook: View {
    @Environment(Workspace.self) private var model
    let deck: Deck
    let refreshToken: Int
    let select: (Flashcard) -> Void
    let start: ([String]) -> Void
    @State private var notes = [MistakeNote]()
    @State private var more = false
    @State private var issue: String?

    var body: some View {
        Group {
            if notes.isEmpty {
                ContentUnavailableView(
                    "Mistake Notebook", systemImage: "book.closed",
                    description: Text(
                        issue
                            ?? "After revealing an answer, open Card History to write a note about what tripped you up."
                    ))
            } else {
                Form {
                    Button("Practice These Cards", systemImage: "play.fill") { start(notes.map(\.id)) }
                    ForEach(notes) { note in
                        if let card = try? model.library.card(note.id) {
                            Button {
                                select(card)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    MathText(note.example?.question ?? card.questionPreview, compact: true).font(
                                        .headline
                                    ).lineLimit(2)
                                    Text(note.body).lineLimit(4)
                                    Text(note.date.formatted()).font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                    .multilineTextAlignment(.leading).padding(.vertical, 4)
                            }.buttonStyle(.plain)
                        }
                    }
                    if more { Button("Show More") { load() } }
                }.formStyle(.grouped)
            }
        }.task(id: refreshToken) {
            notes = []
            load()
        }
    }

    private func load() {
        do {
            let next = try model.library.notes(in: deck.id, limit: 51, offset: notes.count)
            more = next.count > 50
            notes.append(contentsOf: next.prefix(50))
        } catch { issue = error.localizedDescription }
    }
}
