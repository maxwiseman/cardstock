import Foundation

public struct Score: Sendable, Equatable {
    public internal(set) var correct = 0
    public internal(set) var attempts = 0
    public var rate: Double? { attempts == 0 ? nil : Double(correct) / Double(attempts) }
    public var missed: Int { attempts - correct }

    mutating func add(_ success: Bool) {
        attempts += 1
        if success { correct += 1 }
    }
}

public struct DayResult: Identifiable, Sendable {
    public let date: Date
    public var id: Date { date }
    public internal(set) var score = Score()
}

public struct Breakdown: Identifiable, Sendable {
    public let id: String
    public let name: String
    public internal(set) var cards = 0
    public internal(set) var due = 0
    public internal(set) var seen = 0
    public var ready: Int { due + cards - seen }
    public internal(set) var score = Score()
}

public enum Evidence: String, CaseIterable, Sendable {
    case review = "Reviews"
    case quiz = "Quizzes"
    case written = "Written"

    var kind: String {
        switch self {
        case .review: "review"
        case .quiz: "quiz"
        case .written: "written"
        }
    }
}

public struct ProgressReport: Sendable {
    public let days: [DayResult]
    public let groups: [Breakdown]
    public let total: Score
    /// Unique cards attempted in this mode and date range, including retries only once.
    public let distinctCards: Int
    /// Distinct cards whose most recent attempt in the selected window was a miss.
    public let missedCardIDs: [String]
    public let streak: Int
    public var cards: Int { groups.reduce(0) { $0 + $1.cards } }
    public var seen: Int { groups.reduce(0) { $0 + $1.seen } }
    public var due: Int { groups.reduce(0) { $0 + $1.due } }
}

struct AnswerAttempt: Codable {
    var id = UUID().uuidString
    let cardID: String
    let date: Date
    let correct: Bool
    var context: AttemptContext?
}

extension Library {
    /// Start a report on the last activity the learner can still inspect.
    /// An explicit report choice always takes precedence over this default.
    public func latestEvidence(deckID: String? = nil, now: Date = .now) throws -> Evidence? {
        let scope = deckID == nil ? "" : "AND e.parent=?"
        let args: [Value] = deckID.map { [.text($0)] } ?? []
        let kind = try db.query(
            """
            SELECT e.kind FROM objects e
            JOIN objects c ON c.kind='card' AND c.deleted=0 AND c.parent=e.parent
                AND c.id=json_extract(CAST(e.payload AS TEXT),'$.cardID')
            JOIN objects d ON d.kind='deck' AND d.deleted=0 AND d.id=e.parent
            WHERE e.kind IN ('review','quiz','written') AND e.deleted=0 AND e.sort<=? \(scope)
            ORDER BY e.sort DESC,e.id DESC LIMIT 1
            """, [.real(now.timeIntervalSince1970)] + args
        ) { $0.text(0) }.first
        return Evidence.allCases.first { $0.kind == kind }
    }

    func recordAnswer(
        _ card: Flashcard, correct: Bool, written: Bool = false, at date: Date = .now,
        context: AttemptContext? = nil, response: String? = nil
    ) throws {
        try db.transaction {
            let latest = try self.card(card.id)
            guard latest.back == card.back, latest.front == card.front else {
                throw LibraryError(
                    "The card changed during this session. Start a new session to study the updated version.")
            }
            var detail = context ?? AttemptContext()
            if !correct, let response, !response.clean.isEmpty {
                detail.mistakenFor = try matchedAnswer(response, excluding: card)
            }
            let event = AnswerAttempt(
                cardID: card.id, date: date, correct: correct, context: detail.isEmpty ? nil : detail)
            try put(
                event, kind: written ? Evidence.written.kind : Evidence.quiz.kind, id: event.id,
                parent: latest.deckID, date: date, flag: correct)
        }
    }

    /// A nil category means all cards. The empty string selects unassigned cards.
    public func categories(in deckID: String) throws -> [String] {
        try db.query(
            """
            SELECT DISTINCT coalesce(json_extract(CAST(payload AS TEXT),'$.category'),'') AS category
            FROM objects WHERE kind='card' AND deleted=0 AND parent=? ORDER BY category COLLATE NOCASE
            """, [.text(deckID)]
        ) { $0.text(0) }
    }

    public func categorize(_ ids: [String], in deckID: String, as category: String) throws {
        try db.transaction {
            _ = try deck(deckID)
            for id in Set(ids) {
                guard var value: Flashcard = try read("card", id), value.deckID == deckID else {
                    throw LibraryError("A selected card is no longer in this deck.")
                }
                value.category = category
                try store(value)
            }
        }
    }

    /// Group by the card's current category. Categorizing a card after the fact
    /// immediately makes all its prior results useful in the breakdown.
    public func progress(
        deckID: String? = nil, days count: Int = 7, evidence: Evidence = .review,
        now: Date = .now, calendar: Calendar = .current
    ) throws -> ProgressReport {
        guard (1...366).contains(count) else { throw LibraryError("Choose up to a year of activity.") }
        let today = calendar.startOfDay(for: now)
        var days = (0..<count).map {
            DayResult(date: calendar.date(byAdding: .day, value: $0 - count + 1, to: today) ?? today)
        }
        let lookup = Dictionary(uniqueKeysWithValues: days.enumerated().map { ($0.element.date, $0.offset) })
        var groups = [String: Breakdown]()
        let scope = deckID != nil ? "AND c.parent=?" : ""
        let args: [Value] = deckID.map { [.text($0)] } ?? []
        let key = deckID != nil ? "coalesce(json_extract(CAST(c.payload AS TEXT),'$.category'),'')" : "c.parent"
        if deckID == nil {
            try db.each("SELECT id,payload FROM objects WHERE kind='deck' AND deleted=0") { row in
                groups[row.text(0)] = Breakdown(id: row.text(0), name: try row.decode(1, as: Deck.self).name)
            }
        }
        try db.each(
            """
            SELECT \(key) AS category, count(*), count(s.sort), sum(s.sort<=?)
            FROM objects c LEFT JOIN objects s ON s.id=c.id AND s.kind='schedule' AND s.deleted=0
            WHERE c.kind='card' AND c.deleted=0 \(scope) GROUP BY category
            """, [.real(now.timeIntervalSince1970)] + args
        ) { row in
            let group = row.text(0)
            if groups[group] == nil, deckID != nil {
                groups[group] = Breakdown(id: group, name: group.isEmpty ? "Uncategorized" : group)
            }
            groups[group]?.cards = row.int(1)
            groups[group]?.seen = row.int(2)
            groups[group]?.due = row.int(3)
        }

        var lastAttempt = Set<String>()
        var missed = [String]()
        var total = Score()
        var streak = 0
        var lastActive: Date?
        var streakEnded = false
        let eventScope = deckID == nil ? "" : "AND e.parent=?"
        let kind = evidence.kind
        try db.each(
            """
            SELECT \(key),e.sort,e.flag,c.id
            FROM objects e JOIN objects c
              ON c.kind='card' AND c.deleted=0 AND c.id=json_extract(CAST(e.payload AS TEXT),'$.cardID')
            WHERE e.kind=? AND e.deleted=0 AND e.sort<=? \(eventScope)
            ORDER BY e.sort DESC, e.id DESC
            """, [.text(kind), .real(now.timeIntervalSince1970)] + args
        ) { row in
            let group = row.text(0)
            guard groups[group] != nil else { return }
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: row.real(1)))
            if !streakEnded && day != lastActive {
                let gap = calendar.dateComponents([.day], from: day, to: lastActive ?? today).day ?? 2
                if gap <= 1 {
                    streak += 1
                    lastActive = day
                } else {
                    streakEnded = true
                }
            }
            guard let i = lookup[day] else { return }
            let success = row.int(2) == 1
            if lastAttempt.insert(row.text(3)).inserted, !success { missed.append(row.text(3)) }
            days[i].score.add(success)
            groups[group]?.score.add(success)
            total.add(success)
        }
        let ranked = groups.values.sorted {
            let a = $0.score.rate ?? 2
            let b = $1.score.rate ?? 2
            if a != b { return a < b }
            if $0.score.attempts != $1.score.attempts { return $0.score.attempts > $1.score.attempts }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return ProgressReport(
            days: days, groups: ranked, total: total, distinctCards: lastAttempt.count,
            missedCardIDs: missed, streak: streak)
    }
}
