import CardKit
import SwiftUI

enum StudyTool: String {
    case overview = "Study Tools"
    case exam = "Exam Plan"
    case test = "Timed Test"
    case sets = "Smart Sets"
    case confusion = "Compare Cards"
    case notes = "Mistake Notebook"
    case calibration = "Confidence"
    case map = "Knowledge Map"
}

struct StudyTools: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    let deck: Deck
    @State private var panel: StudyTool
    @State private var report: StudyInsights?
    @State private var session: StudySession?
    @State private var issue: String?
    @State private var refreshToken = 0
    @State private var selectedCard: Flashcard?
    @AppStorage("confidenceEnabled") private var confidenceEnabled = false

    init(deck: Deck, entry: StudyTool = .overview) {
        self.deck = deck
        _panel = State(initialValue: entry)
    }

    var body: some View {
        Group {
            #if os(iOS)
                NavigationStack(
                    path: Binding(
                        get: { panel == .overview ? [] : [panel] },
                        set: { panel = $0.last ?? .overview }
                    )
                ) {
                    page(.overview)
                        .navigationDestination(for: StudyTool.self) { page($0) }
                }
            #else
                VStack(spacing: 0) {
                    HStack {
                        Group {
                            if panel != .overview {
                                Button("Back", systemImage: "chevron.left") { panel = .overview }
                                    .labelStyle(.iconOnly).help("Study Tools")
                            } else {
                                Color.clear.frame(height: 1)
                            }
                        }.frame(width: 68, alignment: .leading)
                        Spacer(minLength: 0)
                        Text(panel.rawValue).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                            .frame(width: 68, alignment: .trailing)
                    }.padding(16)
                    Divider()
                    page(panel)
                }
            #endif
        }
        .task(id: refreshToken) {
            let url = model.library.url
            let id = deck.id
            do {
                let value = try await Task.detached(priority: .userInitiated) {
                    try Library(url: url).insights(in: id)
                }.value
                if !Task.isCancelled { report = value }
            } catch { issue = error.localizedDescription }
        }
        .studyPresentation(item: $session, onDismiss: refresh) { active in
            StudyView(session: active)
                .onAppear { model.toolSession = active }
                .onDisappear { if model.toolSession === active { model.toolSession = nil } }
        }
        .sheet(item: $selectedCard, onDismiss: refresh) { CardHistoryView(card: $0) }
        .alert("Study Tools", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { if report == nil { dismiss() } }
        } message: {
            Text(issue ?? "")
        }
        #if os(macOS)
            .frame(width: 640, height: 620)
        #endif
    }

    private func page(_ destination: StudyTool) -> some View {
        Group {
            if let report {
                content(report, panel: destination)
            } else {
                ProgressView("Loading activity…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        #if os(iOS)
            .navigationTitle(destination.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        #endif
    }

    @ViewBuilder private func content(_ report: StudyInsights, panel: StudyTool) -> some View {
        switch panel {
        case .overview:
            Form {
                Section {
                    row(
                        .exam, "calendar",
                        summary: report.plan.map { $0.days == 0 ? "Ended" : "\($0.todayLeft) left today" })
                    row(.test, "timer")
                } header: {
                    Text(deck.name)
                }
                Section("Focus") {
                    row(.sets, "line.3.horizontal.decrease.circle")
                    row(
                        .confusion, "rectangle.split.2x1",
                        summary: report.pairs.isEmpty
                            ? nil : (report.pairs.count == 1 ? "1 pair" : "\(report.pairs.count) pairs"))
                    row(.map, "point.3.connected.trianglepath.dotted")
                }
                Section("Reflect") {
                    row(.notes, "book.closed")
                    row(.calibration, "gauge.with.dots.needle.67percent")
                }
            }.formStyle(.grouped)
        case .exam:
            ExamPlanner(deck: deck, progress: report.plan, refresh: refresh) { mode, ids in
                start(ids, mode: mode, title: "Exam plan")
            }
        case .test:
            TimedTestSetup(total: report.allIDs.count, blanks: report.blanks.count) { configuration in
                do { session = try StudySession(library: model.library, deckID: deck.id, test: configuration) } catch {
                    issue = error.localizedDescription
                }
            }
        case .sets:
            Form {
                Section {
                    ForEach(SmartSet.allCases, id: \.self) { group in
                        let ids = report.groups[group] ?? []
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(group.rawValue).fontWeight(.medium)
                                Text(group.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(ids.count, format: .number).foregroundStyle(.secondary).monospacedDigit()
                            studyMenu(ids, title: group.rawValue)
                        }.padding(.vertical, 3)
                    }
                } footer: {
                    Text("Sets update from reviews, quizzes and written answers. A session uses up to 50 cards.")
                }
                if !report.formulas.isEmpty || !report.blanks.isEmpty {
                    Section("Question types") {
                        if !report.formulas.isEmpty {
                            Button("Solve Formulas (\(report.formulas.count))", systemImage: "function") {
                                start(report.formulas.shuffled(), mode: .write, title: "Formulas")
                            }
                        }
                        if !report.blanks.isEmpty {
                            Button("Fill in the Blanks (\(report.blanks.count))", systemImage: "text.insert") {
                                start(report.blanks.shuffled(), mode: .write, title: "Fill in the blank")
                            }
                        }
                    }
                }
            }.formStyle(.grouped)
        case .map:
            KnowledgeMapView(deck: deck) { ids in start(ids, mode: .practice, title: "Linked cards") }
        case .confusion:
            PairPractice(pairs: report.pairs) { pair in
                start([pair.first, pair.second].shuffled(), mode: .quiz, title: "Compare cards", compare: true)
            }
        case .notes:
            Notebook(
                deck: deck, refreshToken: refreshToken,
                select: { selectedCard = $0 },
                start: { ids in start(ids, mode: .practice, title: "Mistake notebook") })
        case .calibration:
            Form {
                Section {
                    Toggle("Rate confidence before answering", isOn: $confidenceEnabled)
                } footer: {
                    Text(
                        "Optionally rate yourself before a review, quiz or written answer. Only unassisted attempts count here."
                    )
                }
                Section("Last 30 days") {
                    ForEach(Confidence.allCases.reversed(), id: \.self) { level in
                        let score = report.confidence[level]
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text(level.title)
                                Spacer()
                                if let score, let rate = score.rate {
                                    Text(
                                        "\(score.correct) of \(score.attempts) · \(rate.formatted(.percent.precision(.fractionLength(0))))"
                                    )
                                    .foregroundStyle(.secondary)
                                } else {
                                    Text("No ratings").foregroundStyle(.secondary)
                                }
                            }
                            if let rate = score?.rate { ProgressView(value: rate).tint(deck.theme.accent) }
                        }.padding(.vertical, 4)
                    }
                }
                Section {
                    ForEach([SmartSet.overconfident, .hesitant], id: \.self) { group in
                        let ids = report.groups[group] ?? []
                        HStack {
                            Text(group.rawValue)
                            Spacer()
                            Text(ids.count, format: .number).foregroundStyle(.secondary)
                            studyMenu(ids, title: group.rawValue)
                        }
                    }
                }
            }.formStyle(.grouped)
        }
    }

    private func row(_ destination: StudyTool, _ symbol: String, summary: String? = nil) -> some View {
        Button {
            panel = destination
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(deck.theme.accent).frame(width: 24)
                Text(destination.rawValue)
                Spacer()
                if let summary { Text(summary).font(.callout).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }.contentShape(Rectangle()).frame(minHeight: 29)
        }.buttonStyle(.plain)
    }

    private func studyMenu(_ ids: [String], title: String) -> some View {
        Menu {
            Button("Practice") { start(ids, mode: .practice, title: title) }
            Button("Quiz") { start(ids, mode: .quiz, title: title) }
            Button("Write") { start(ids, mode: .write, title: title) }
        } label: {
            Label("Study \(title)", systemImage: "play.circle").labelStyle(.iconOnly).font(.title3)
                .frame(minWidth: 28, minHeight: 28)
        }.fixedSize().menuStyle(.borderlessButton).disabled(ids.isEmpty)
    }

    private func refresh() {
        model.refresh()
        refreshToken += 1
    }

    private func start(_ ids: [String], mode: StudyMode, title: String, compare: Bool = false) {
        do {
            session = try StudySession(
                library: model.library, mode: mode, deckID: deck.id,
                ids: Array(ids.prefix(50)), title: title, comparePair: compare)
        } catch { issue = error.localizedDescription }
    }
}

private struct TimedTestSetup: View {
    let total: Int
    let blanks: Int
    let start: (TimedTest) -> Void
    @State private var count: Int
    @State private var minutes = 10
    @State private var types: Set<TestQuestion>

    init(total: Int, blanks: Int, start: @escaping (TimedTest) -> Void) {
        self.total = total
        self.blanks = blanks
        self.start = start
        _count = State(initialValue: min(10, max(1, total)))
        _types = State(initialValue: Set(TestQuestion.allCases.filter { $0 != .blank || blanks > 0 }))
    }

    var body: some View {
        Form {
            Section {
                Stepper(
                    count == 1 ? "1 question" : "Up to \(count) questions", value: $count,
                    in: 1...max(1, min(total, 50)))
                Stepper("\(minutes) \(minutes == 1 ? "minute" : "minutes")", value: $minutes, in: 1...120)
            }
            Section {
                ForEach(TestQuestion.allCases, id: \.self) { type in
                    Toggle(
                        type.rawValue,
                        isOn: Binding(
                            get: { types.contains(type) },
                            set: { value in
                                if value { types.insert(type) } else { types.remove(type) }
                            })
                    ).disabled(type == .blank && blanks == 0)
                }
            } header: {
                Text("Question types")
            } footer: {
                Text(
                    "The test alternates between available types. Confirmed answers count toward quiz and written scores. Skipped questions are available to retry."
                )
            }
            Button("Start Test", systemImage: "timer") {
                start(TimedTest(count: count, seconds: minutes * 60, types: types))
            }.disabled(types.isEmpty || total == 0)
        }.formStyle(.grouped)
    }
}
