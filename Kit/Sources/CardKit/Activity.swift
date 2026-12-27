import Foundation

public enum Confidence: Int, Codable, CaseIterable, Sendable {
    case guessing = 1
    case unsure, certain
    public var title: String {
        switch self {
        case .guessing: "Guessing"
        case .unsure: "Unsure"
        case .certain: "Certain"
        }
    }
}

public struct AttemptContext: Codable, Sendable {
    public let confidence: Confidence?
    public let hints: Int
    public internal(set) var mistakenFor: String?

    public init(confidence: Confidence? = nil, hints: Int = 0) {
        self.confidence = confidence
        self.hints = max(0, hints)
    }
    public var assisted: Bool { hints > 0 }
    var isEmpty: Bool { confidence == nil && !assisted && mistakenFor == nil }
}

public struct CardEvent: Sendable, Identifiable {
    public let id: String
    public let date: Date
    public let evidence: Evidence
    public let correct: Bool
    public let grade: Grade?
    public let context: AttemptContext?
}

public struct MistakeNote: Identifiable, Sendable, Codable {
    public let id: String
    public let body: String
    public let date: Date
    /// The generated example the learner chose to annotate. Never stores a typed response.
    public let example: FormulaProblem?
}

extension Library {
    /// A wrong choice identifies a pair only when exactly one other answer
    /// matches. Never retain a learner's typed response or guess from tags.
    func matchedAnswer(_ answer: String, excluding card: Flashcard) throws -> String? {
        let matches = try db.query(
            """
            SELECT id,json_extract(CAST(payload AS TEXT),'$.back') AS answer
            FROM objects WHERE kind='card' AND deleted=0 AND parent=? AND id<>?
            AND lower(trim(json_extract(CAST(payload AS TEXT),'$.back')))=lower(?) LIMIT 2
            """, [.text(card.deckID), .text(card.id), .text(answer.clean)]
        ) { ($0.text(0), $0.text(1)) }
        guard matches.count == 1, QuizChoices.key(matches[0].1) == QuizChoices.key(answer),
            QuizChoices.key(answer) != QuizChoices.key(card.back)
        else { return nil }
        return matches[0].0
    }

    public func history(of id: String, limit: Int = 50, offset: Int = 0) throws -> [CardEvent] {
        _ = try card(id)
        return try db.query(
            """
            SELECT kind,id,sort,flag,payload FROM objects
            WHERE kind IN ('review','written','quiz') AND deleted=0
            AND json_extract(CAST(payload AS TEXT),'$.cardID')=?
            ORDER BY sort DESC,id DESC LIMIT ? OFFSET ?
            """, [.text(id), .int(min(200, max(0, limit))), .int(max(0, offset))]
        ) { row in
            let kind = row.text(0)
            let review = kind == "review" ? try row.decode(4, as: Review.self) : nil
            let context = review == nil ? try row.decode(4, as: AnswerAttempt.self).context : review?.context
            return CardEvent(
                id: row.text(1), date: Date(timeIntervalSince1970: row.real(2)),
                evidence: kind == "review" ? .review : (kind == "quiz" ? .quiz : .written),
                correct: row.int(3) == 1, grade: review?.grade, context: context)
        }
    }

    public func note(for id: String) throws -> MistakeNote? { try read("note", id) }

    public func saveNote(_ text: String, for id: String, example: FormulaProblem? = nil, at now: Date = .now) throws {
        guard text.count <= 6000 else { throw LibraryError("Keep the note under 6,000 characters.") }
        try db.transaction {
            let card = try card(id)
            if text.clean.isEmpty {
                try tombstone("note", id: id)
            } else {
                let problem: FormulaProblem?
                if card.formula != nil {
                    problem = try example ?? note(for: id)?.example
                } else {
                    problem = nil
                }
                try put(
                    MistakeNote(id: id, body: text.clean, date: now, example: problem), kind: "note",
                    id: id, parent: card.deckID, date: now)
            }
        }
    }

    public func notes(in deckID: String, limit: Int = 50, offset: Int = 0) throws -> [MistakeNote] {
        try db.query(
            """
            SELECT n.payload FROM objects n JOIN objects c
            ON c.kind='card' AND c.deleted=0 AND c.id=n.id
            WHERE n.kind='note' AND n.deleted=0 AND n.parent=?
            ORDER BY n.sort DESC,n.id LIMIT ? OFFSET ?
            """, [.text(deckID), .int(max(0, min(200, limit))), .int(max(0, offset))]
        ) { try $0.decode(0) }
    }
}
