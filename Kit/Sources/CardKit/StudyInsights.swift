import Foundation

public struct ExamPlan: Codable, Sendable, Equatable {
    public let deckID: String
    public let started: Date
    public var categories: Set<String>
    private var targetDay: DateComponents

    public init(
        deckID: String, target: Date, categories: Set<String> = [], started: Date = .now,
        calendar: Calendar = .current
    ) {
        self.deckID = deckID
        self.categories = categories
        self.started = started
        // Keep the same local exam day across time zones.
        self.targetDay = Self.day(target, calendar: calendar)
    }

    private static func day(_ date: Date, calendar: Calendar) -> DateComponents {
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = calendar.timeZone
        return civil.dateComponents([.year, .month, .day], from: date)
    }

    public func target(in calendar: Calendar = .current) -> Date {
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = calendar.timeZone
        return civil.date(from: targetDay) ?? started
    }

    public func daysLeft(now: Date = .now, calendar: Calendar = .current) -> Int {
        let distance =
            calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: target(in: calendar)).day ?? 0
        return max(0, distance + 1)
    }
}

public struct ExamProgress: Sendable {
    public let plan: ExamPlan
    public let cardCount: Int
    public let readyCount: Int
    public let earned: Int
    public var goal: Int { cardCount * 2 }
    public let days: Int
    public let todayGoal: Int
    public let todayLeft: Int
    public let queue: [String]
}

public enum SmartSet: String, CaseIterable, Sendable {
    case frequentMisses = "Frequently Missed"
    case neglected = "Unseen for 30 Days"
    case weakFormulas = "Weakest Formulas"
    case overconfident = "Confident Misses"
    case hesitant = "Second Guesses"

    public var detail: String {
        switch self {
        case .frequentMisses: "Missed at least twice in the last 30 days"
        case .neglected: "No scored attempt for at least 30 days"
        case .weakFormulas: "Formulas below 80% in the last 30 days"
        case .overconfident: "Last rated certain but answered incorrectly"
        case .hesitant: "Last rated unsure or guessing but answered correctly"
        }
    }
}

public struct ConfusedPair: Identifiable, Sendable {
    public let first: String
    public let second: String
    public internal(set) var count: Int
    public internal(set) var latest: Date
    public var id: String { first + ":" + second }
}

public struct StudyInsights: Sendable {
    public let plan: ExamProgress?
    public let groups: [SmartSet: [String]]
    public let pairs: [ConfusedPair]
    public let confidence: [Confidence: Score]
    public let formulas: [String]
    public let blanks: [String]
    public let allIDs: [String]
}

private struct CardResults {
    let id: String
    let inScope: Bool
    let formula: Bool
    let cloze: Bool
    let due: Bool
    var lastSeen: Date
    var lastMiss = false
    var latestRating: (Confidence, Bool)?
    var recent = Score()
    var points = 0
    var dawn = 0
}

extension Library {
    public func exam(in deckID: String) throws -> ExamPlan? { try read("exam", deckID) }

    public func saveExam(_ plan: ExamPlan, at now: Date = .now, calendar: Calendar = .current) throws {
        _ = try deck(plan.deckID)
        guard plan.daysLeft(now: now, calendar: calendar) > 0 else {
            throw LibraryError("Choose today or a future date.")
        }
        let available = Set(try categories(in: plan.deckID))
        guard !available.isEmpty, plan.categories.isSubset(of: available) else {
            throw LibraryError("Choose categories that contain cards.")
        }
        try put(plan, kind: "exam", id: plan.deckID, parent: plan.deckID, date: plan.target(in: calendar))
    }

    public func removeExam(in deckID: String) throws { try tombstone("exam", id: deckID) }

    /// The report keeps only card IDs and compact counters. Full prompts,
    /// answers and media are fetched only for the next bounded study queue.
    public func insights(in deckID: String, now: Date = .now, calendar: Calendar = .current) throws -> StudyInsights {
        _ = try deck(deckID)
        let exam = try exam(in: deckID)
        let today = calendar.startOfDay(for: now)
        let since = calendar.date(byAdding: .day, value: -30, to: now) ?? today
        var rows = [String: CardResults]()
        try db.each(
            """
            SELECT c.id,c.sort,s.sort,json_extract(CAST(s.payload AS TEXT),'$.memory.lastReview'),
                   coalesce(json_extract(CAST(c.payload AS TEXT),'$.category'),''),
                   json_extract(CAST(c.payload AS TEXT),'$.front'),json_extract(CAST(c.payload AS TEXT),'$.back'),
                   json_type(CAST(c.payload AS TEXT),'$.formula')
            FROM objects c LEFT JOIN objects s ON s.kind='schedule' AND s.deleted=0 AND s.id=c.id
            WHERE c.kind='card' AND c.deleted=0 AND c.parent=?
            """, [.text(deckID)]
        ) { row in
            let id = row.text(0)
            let category = row.text(4)
            let scope = exam?.categories ?? []
            let front = row.text(5)
            let formula = !row.isNull(7) || MathMarkup(front).hasMath || MathMarkup(row.text(6)).hasMath
            let seen =
                row.isNull(3)
                ? Date(timeIntervalSince1970: row.real(1)) : Date(timeIntervalSinceReferenceDate: row.real(3))
            rows[id] = CardResults(
                id: id, inScope: scope.isEmpty || scope.contains(category),
                formula: formula, cloze: front.contains("[…]") || front.contains("[...]"),
                due: !row.isNull(2) && row.real(2) <= now.timeIntervalSince1970, lastSeen: seen)
        }

        var calibration = [Confidence: Score]()
        var confusions = [String: ConfusedPair]()
        try db.each(
            """
            SELECT json_extract(CAST(payload AS TEXT),'$.cardID'),sort,flag,
                   json_extract(CAST(payload AS TEXT),'$.context.confidence'),
                   json_extract(CAST(payload AS TEXT),'$.context.hints'),
                   json_extract(CAST(payload AS TEXT),'$.context.mistakenFor')
            FROM objects WHERE deleted=0 AND kind IN ('review','quiz','written') AND parent=? AND sort<=?
            ORDER BY sort,id
            """, [.text(deckID), .real(now.timeIntervalSince1970)]
        ) { event in
            let id = event.text(0)
            guard var row = rows[id] else { return }
            let date = Date(timeIntervalSince1970: event.real(1))
            let assisted = event.int(4) > 0
            let right = event.int(2) == 1 && !assisted
            row.lastSeen = max(row.lastSeen, date)
            row.lastMiss = !right
            if date >= since {
                row.recent.add(right)
                if let rating = Confidence(rawValue: event.int(3)), !assisted {
                    calibration[rating, default: Score()].add(right)
                    row.latestRating = (rating, right)
                }
                let other = event.text(5)
                if !right, other != id, rows[other] != nil {
                    let pair = ConfusedPair(first: min(id, other), second: max(id, other), count: 0, latest: date)
                    confusions[pair.id, default: pair].count += 1
                    confusions[pair.id]?.latest = date
                }
            }
            if let exam, row.inScope, date >= exam.started {
                row.points = right ? min(2, row.points + 1) : 0
                if date < today { row.dawn = row.points }
            }
            rows[id] = row
        }

        let ordered = rows.values.sorted { lhs, rhs in
            if lhs.lastMiss != rhs.lastMiss { return lhs.lastMiss }
            if lhs.due != rhs.due { return lhs.due }
            if lhs.lastSeen != rhs.lastSeen { return lhs.lastSeen < rhs.lastSeen }
            return lhs.id < rhs.id
        }
        let groups: [SmartSet: [String]] = [
            .frequentMisses: ordered.filter { $0.recent.missed >= 2 }
                .sorted { $0.recent.missed > $1.recent.missed }.map(\.id),
            .neglected: ordered.filter { $0.lastSeen <= since }.map(\.id),
            .weakFormulas: ordered.filter { $0.formula && ($0.recent.rate ?? 1) < 0.8 }
                .sorted { ($0.recent.rate ?? 1) < ($1.recent.rate ?? 1) }.map(\.id),
            .overconfident: ordered.filter { $0.latestRating?.0 == .certain && $0.latestRating?.1 == false }.map(\.id),
            .hesitant: ordered.filter { $0.latestRating?.0 != .certain && $0.latestRating?.1 == true }.map(\.id),
        ]
        let pairs = confusions.values.filter { $0.count >= 2 }.sorted {
            $0.count == $1.count ? $0.latest > $1.latest : $0.count > $1.count
        }
        let plan = exam.map { plan in
            let scope = ordered.filter(\.inScope)
            let days = plan.daysLeft(now: now, calendar: calendar)
            let earned = scope.reduce(0) { $0 + $1.points }
            let previous = scope.reduce(0) { $0 + $1.dawn }
            let remaining = scope.count * 2 - previous
            let quota = (remaining + max(1, days) - 1) / max(1, days)
            let left = max(0, quota - (earned - previous))
            let pending = scope.filter { $0.points < 2 }.sorted { $0.points < $1.points }
            return ExamProgress(
                plan: plan, cardCount: scope.count, readyCount: scope.count - pending.count,
                earned: earned, days: days, todayGoal: quota, todayLeft: left,
                queue: pending.prefix(min(25, left)).map(\.id))
        }
        return StudyInsights(
            plan: plan, groups: groups, pairs: pairs, confidence: calibration,
            formulas: ordered.filter(\.formula).map(\.id), blanks: ordered.filter(\.cloze).map(\.id),
            allIDs: ordered.map(\.id))
    }
}
