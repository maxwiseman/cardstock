import CardKit
import SwiftUI

extension Score {
    fileprivate var percent: String {
        rate.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—"
    }
}

struct ProgressDashboard: View {
    @Environment(Workspace.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    @ScaledMetric(relativeTo: .caption) private var compactDiameter: CGFloat = 88
    @Environment(\.dynamicTypeSize) private var typeSize
    var deckID: String?
    var showCards: ((String) -> Void)?
    @State private var report: ProgressReport?
    @State private var period = 7
    @State private var chosenSource: Evidence?
    @State private var latestSource: Evidence = .review
    @State private var selectedDate: Date?

    private var source: Evidence { chosenSource ?? latestSource }

    init(deckID: String? = nil, initial: DeckReport? = nil, showCards: ((String) -> Void)? = nil) {
        self.deckID = deckID
        self.showCards = showCards
        _period = State(initialValue: initial?.period ?? 7)
        _chosenSource = State(initialValue: initial?.source)
    }

    private var isDeck: Bool { deckID != nil }
    private var compact: Bool { width == .compact }
    private var tint: Color {
        let theme = model.summary(deckID)?.deck.theme
        return theme == .citrus || theme == .sand ? .indigo : theme?.accent ?? .indigo
    }
    private var metric: String { source == .review ? "Recall" : "Accuracy" }
    private var coverageLabel: String {
        switch source {
        case .review: "Cards reviewed"
        case .quiz: "Cards quizzed"
        case .written: "Cards answered"
        }
    }
    private var explanation: String {
        switch source {
        case .review: "Recall counts Hard, Good and Easy as remembered. Lowest recall appears first."
        case .quiz: "Accuracy counts correct quiz answers, including retries. Lowest accuracy appears first."
        case .written: "Accuracy uses your confirmed written results, including retries. Lowest accuracy appears first."
        }
    }

    private var emptyMessage: String {
        switch source {
        case .review: "Grade a card to start tracking recall."
        case .quiz: "Answer a quiz question to see results."
        case .written: "Confirm an answer in Write to see results."
        }
    }

    var body: some View {
        ScrollView {
            if let report {
                VStack(alignment: .leading, spacing: compact ? 16 : 22) {
                    #if os(macOS)
                        if let deckID, let deck = model.summary(deckID)?.deck {
                            Text(deck.name)
                                .font(.system(size: 28, weight: .bold))
                                .lineLimit(2).accessibilityAddTraits(.isHeader)
                        }
                    #endif
                    selectors
                    VStack(spacing: compact ? 13 : 20) {
                        let layout =
                            compact ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 32))
                        layout {
                            summary(report)
                            trend(report)
                        }
                        if !compact {
                            Divider()
                            HStack {
                                stat(source == .review ? "Reviews" : "Answers", "\(report.total.attempts)")
                                Divider().frame(height: 34)
                                stat("Day streak", "\(report.streak)")
                                Divider().frame(height: 34)
                                stat(coverageLabel, "\(report.distinctCards)/\(report.cards)")
                            }
                        }
                    }
                    #if os(macOS)
                        .padding(22)
                        .background(tint.opacity(0.065), in: .rect(cornerRadius: 22))
                        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(tint.opacity(0.15)))
                    #else
                        .padding(.bottom, 8)
                    #endif
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(isDeck ? "By category" : "By deck").font(.title2.bold())
                            Spacer()
                            if !report.missedCardIDs.isEmpty {
                                Button {
                                    do {
                                        model.studySession = try StudySession(library: model.library, missedIn: report)
                                    } catch { model.report(error) }
                                } label: {
                                    Label("Practice Misses", systemImage: "arrow.counterclockwise")
                                        .font(.callout.weight(.medium))
                                }
                                .buttonStyle(.bordered)
                                .help("Practice up to 50 cards whose latest answer in this period was incorrect.")
                            }
                        }
                        if !compact {
                            Text(explanation).font(.callout).foregroundStyle(.secondary)
                        }
                        if isDeck && report.groups.allSatisfy({ $0.id.isEmpty }) {
                            Text(
                                "Add categories such as Vocabulary and Key Dates in the card editor or select multiple cards to categorize together."
                            )
                            .foregroundStyle(.secondary).padding(.top, 5)
                        }
                    }
                    if report.groups.isEmpty {
                        ContentUnavailableView("No Cards Yet", systemImage: "rectangle.stack")
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(report.groups) { group in
                                breakdown(group)
                                Divider()
                            }
                        }
                    }
                    if compact {
                        DisclosureGroup("Details") {
                            LabeledContent(source == .review ? "Reviews" : "Answers", value: "\(report.total.attempts)")
                            LabeledContent("Day streak", value: "\(report.streak)")
                            LabeledContent(coverageLabel, value: "\(report.distinctCards) of \(report.cards)")
                            Text(explanation).foregroundStyle(.secondary)
                            metricsHelp
                        }.font(.subheadline)
                    } else {
                        metricsHelp
                    }
                }
                .padding(compact ? 18 : 24)
                .frame(maxWidth: 1000)
                .frame(maxWidth: .infinity)
            } else {
                ProgressView().padding(40)
            }
        }
        .onChange(of: period) { selectedDate = nil }
        .onChange(of: source) { selectedDate = nil }
        .task(id: Request(deck: deckID, period: period, source: chosenSource, revision: model.revision)) {
            let url = model.library.url
            let scope = deckID
            let count = period
            let choice = chosenSource
            do {
                let (mode, value) = try await Task.detached(priority: .userInitiated) {
                    let library = try Library(url: url)
                    let evidence = try choice ?? library.latestEvidence(deckID: scope) ?? .review
                    return (evidence, try library.progress(deckID: scope, days: count, evidence: evidence))
                }.value
                if !Task.isCancelled {
                    latestSource = mode
                    report = value
                }
            } catch { if !Task.isCancelled { model.report(error) } }
        }
    }

    private struct Request: Equatable {
        let deck: String?
        let period: Int
        let source: Evidence?
        let revision: Int
    }

    private var metricsHelp: some View {
        Text(
            "Each card counts once in the selected period. The streak counts consecutive study days in this mode."
        )
        .font(.caption).foregroundStyle(.secondary)
    }

    private var selectors: some View {
        HStack {
            let modes = Picker("Mode", selection: Binding(get: { source }, set: { chosenSource = $0 })) {
                ForEach(Evidence.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden()
            if compact {
                modes.pickerStyle(.menu).tint(.primary).fontWeight(.medium)
            } else {
                modes.pickerStyle(.segmented).frame(maxWidth: 320, alignment: .leading)
            }
            Spacer()
            Picker("Period", selection: $period) {
                ForEach([7, 30, 90], id: \.self) { Text("\($0) days").tag($0) }
            }.pickerStyle(.menu).labelsHidden().fixedSize()
                .tint(.secondary)
        }
    }

    private func summary(_ result: ProgressReport) -> some View {
        let size: CGFloat = compact ? min(144, max(84, compactDiameter)) : 138
        let stroke: CGFloat = compact ? 8 : 11
        return HStack(spacing: 18) {
            ZStack {
                Circle().stroke(tint.opacity(0.15), lineWidth: stroke)
                Circle()
                    .trim(from: 0, to: result.total.rate ?? 0)
                    .stroke(tint.gradient, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: compact ? -1 : 2) {
                    Text(result.total.percent)
                        .font(.system(size: compact ? size * 0.24 : 34, weight: .semibold, design: .rounded))
                        .minimumScaleFactor(0.65).lineLimit(1)
                        .contentTransition(.numericText())
                    Text(metric).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.5)
                }
                .frame(maxWidth: size * 0.72)
            }
            .frame(width: size, height: size).padding(stroke / 2)
            .accessibilityElement(children: .combine)
            if compact {
                VStack(alignment: .leading, spacing: 8) {
                    key(tint, "\(result.total.correct) \(source == .review ? "recalled" : "correct")")
                    key(.orange, "\(result.total.missed) missed")
                    if result.streak > 0 {
                        Text("\(result.streak)-day streak").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func key(_ color: Color, _ title: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).font(.callout).monospacedDigit()
        }
    }

    private func trend(_ report: ProgressReport) -> some View {
        let maximum = max(1, report.days.map(\.score.attempts).max() ?? 1)
        let selected = report.days.first { $0.date == selectedDate }
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 15) {
                if let selected {
                    Text(selected.date.formatted(.dateTime.month().day())).fontWeight(.medium)
                    Text("\(selected.score.correct) of \(selected.score.attempts) · \(selected.score.percent)")
                        .foregroundStyle(.secondary)
                } else if !compact {
                    key(tint, "\(report.total.correct) \(source == .review ? "recalled" : "correct")")
                    key(.orange, "\(report.total.missed) missed")
                }
            }.font(.callout)
            HStack(alignment: .bottom, spacing: period == 7 ? 9 : (period == 30 ? 3 : 1)) {
                ForEach(report.days) { day in
                    let unit = CGFloat(88) / CGFloat(maximum)
                    let score = day.score
                    let caption = day.date.formatted(.dateTime.month().day())
                    Button {
                        selectedDate = selectedDate == day.date ? nil : day.date
                    } label: {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            VStack(spacing: 0) {
                                if score.missed > 0 { Color.orange.frame(height: unit * CGFloat(score.missed)) }
                                if score.correct > 0 { tint.frame(height: unit * CGFloat(score.correct)) }
                                if score.attempts == 0 { tint.opacity(0.18).frame(height: 3) }
                            }
                            .frame(maxWidth: 40)
                            .clipShape(.rect(cornerRadius: period == 7 ? 6 : 2))
                        }
                        .frame(maxWidth: .infinity, minHeight: 95, maxHeight: 95)
                        .opacity(selectedDate == nil || selectedDate == day.date ? 1 : 0.45)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(caption), \(score.correct) of \(score.attempts) correct")
                    .help("\(caption) · \(score.attempts) attempts · \(score.percent)")
                }
            }
            .background {
                VStack(spacing: 0) {
                    ForEach(0..<3) { _ in
                        Divider().opacity(0.5)
                        Spacer()
                    }
                }
            }
            .overlay {
                if report.total.attempts == 0 {
                    Text(emptyMessage)
                        .font(.callout).multilineTextAlignment(.center).foregroundStyle(.secondary)
                        .padding(8)
                }
            }
            HStack(spacing: 9) {
                if period == 7 {
                    ForEach(report.days) { day in
                        Text(
                            day.date.formatted(.dateTime.weekday(typeSize.isAccessibilitySize ? .narrow : .abbreviated))
                        )
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(day.date.formatted(.dateTime.weekday(.wide)))
                    }
                } else {
                    if let first = report.days.first { Text(first.date.formatted(.dateTime.month().day())) }
                    Spacer()
                    Text("Today")
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(spacing: 3) {
            Text(value).font(.system(.title2, design: .rounded, weight: .semibold)).minimumScaleFactor(0.6).lineLimit(1)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
    }

    private func breakdown(_ group: Breakdown) -> some View {
        let id = deckID ?? group.id
        let category = isDeck ? group.id : nil
        let color = isDeck ? tint : model.summary(id)?.deck.theme.accent ?? tint
        return HStack(spacing: 14) {
            Button {
                if isDeck {
                    showCards?(group.id)
                } else {
                    #if os(iOS)
                        model.reports = [DeckReport(deckID: group.id, source: source, period: period)]
                    #else
                        model.navigate(.deck(group.id))
                    #endif
                }
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        if !compact {
                            Image(systemName: isDeck ? "tag.fill" : "rectangle.stack.fill").foregroundStyle(color)
                        }
                        Text(group.name).font(.headline).lineLimit(1)
                        Spacer()
                        Text(group.score.percent).font(.headline.monospacedDigit())
                    }
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.secondary.opacity(0.15))
                            if let rate = group.score.rate {
                                Capsule().fill(rate < 0.7 ? Color.orange : color).frame(width: proxy.size.width * rate)
                            }
                        }
                    }.frame(height: 6)
                    HStack {
                        Text(
                            "\(group.cards) \(group.cards == 1 ? "card" : "cards")"
                                + (group.due > 0 ? " · \(group.due) due" : ""))
                        Spacer()
                        if group.score.attempts > 0 {
                            Text(
                                "\(group.score.correct) of \(group.score.attempts) \(source == .review ? "recalled" : "correct")"
                            )
                        } else {
                            Text("No attempts")
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                Button("Review", systemImage: "calendar") { model.start(.review, deckID: id, category: category) }
                    .disabled(group.ready == 0)
                Button("Practice", systemImage: "rectangle.on.rectangle") {
                    model.start(.practice, deckID: id, category: category)
                }
                Button("Quiz", systemImage: "checklist") { model.start(.quiz, deckID: id, category: category) }
                Button("Write", systemImage: "pencil.line") { model.start(.write, deckID: id, category: category) }
            } label: {
                if compact {
                    Image(systemName: "play.circle").font(.title2).frame(minWidth: 38, minHeight: 44)
                } else {
                    Label("Study", systemImage: "play.fill")
                }
            }
            .fixedSize().disabled(group.cards == 0)
            .accessibilityLabel("Study \(group.name)")
        }.padding(.vertical, 12)
    }
}
