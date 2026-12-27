import Foundation

/// A draft keeps the exact card revision that the proposed edit was based on.
/// Only the server's in-memory session holds drafts. They never sync.
public struct AgentDraft: Sendable {
    public let before: Flashcard?
    public var card: Flashcard
    fileprivate let revision: String?

    public init(new card: Flashcard) {
        before = nil
        self.card = card
        revision = nil
    }

    fileprivate init(card: Flashcard, revision: String) {
        before = card
        self.card = card
        self.revision = revision
    }
}

public struct AgentProposal: Sendable {
    public let deckID: String
    public let changes: [AgentDraft]
    fileprivate let deckRevision: String
}

/// The saved sides of a formula card are only the editor's example. Keep
/// the generated inputs and answer together for the duration of a question.
public struct AgentFormulaDraw: Sendable {
    public let cardID: String
    public let problem: FormulaProblem
    fileprivate let revision: String

    fileprivate func validate(cardID: String, revision: String) throws {
        guard self.cardID == cardID, self.revision == revision else {
            throw LibraryError("This draw belongs to a different card or revision. Request a fresh question.")
        }
    }
}

extension Flashcard {
    /// The text-only server cannot show a mask, play audio or interpret an
    /// image on the learner's behalf. Keep these cards available for browsing.
    public var needsMediaForPractice: Bool {
        occlusion != nil || frontImage != nil || frontAudio != nil || backImage != nil || backAudio != nil
    }
}

/// No response text or explanation is retained in this receipt. A learner
/// confirms a result separately, while the card revision is still current.
public struct AnswerCheck: Sendable {
    public let cardID: String
    public let written: Bool
    public let verdict: WrittenAssessment.Outcome
    public let method: WrittenAssessment.Source
    fileprivate let revision: String
    public var assisted: Bool { context.assisted }
    fileprivate let context: AttemptContext
}

extension Library {
    private func revision(_ kind: String, _ id: String) throws -> String? {
        try db.query(
            "SELECT revision FROM objects WHERE kind=? AND id=? AND deleted=0",
            [.text(kind), .text(id)]
        ) { $0.text(0) }.first
    }

    public func editDraft(for id: String, in deckID: String) throws -> AgentDraft {
        let matches = try db.query(
            """
            SELECT payload,revision FROM objects
            WHERE kind='card' AND id=? AND parent=? AND deleted=0
            """, [.text(id), .text(deckID)]
        ) { row in
            AgentDraft(card: try row.decode(0), revision: row.text(1))
        }
        guard let draft = matches.first else { throw LibraryError("A card is missing or belongs to another deck.") }
        return draft
    }

    public func propose(_ drafts: [AgentDraft], in deckID: String) throws -> AgentProposal {
        guard (1...25).contains(drafts.count), Set(drafts.map(\.card.id)).count == drafts.count else {
            throw LibraryError("Propose 1–25 distinct cards at a time.")
        }
        guard let deckRevision = try revision("deck", deckID) else { throw LibraryError("Deck not found.") }
        let changes = try drafts.map { input -> AgentDraft in
            var draft = input
            let card = input.card
            let sameCard = input.before.map { $0.deckID == deckID && $0.id == card.id } ?? true
            guard card.deckID == deckID, sameCard,
                try revision("card", card.id) == draft.revision
            else {
                throw LibraryError("A card changed or belongs to another deck. Read it again before proposing edits.")
            }
            if let original = draft.before, original.formula != nil || original.occlusion != nil,
                original.front != card.front || original.back != card.back
            {
                throw LibraryError("Use the formula or diagram editor in Cardstock to change the sides of this card.")
            }
            draft.card = try normalized(card)
            guard draft.before != draft.card else { throw LibraryError("A proposed edit has no changes.") }
            return draft
        }
        return AgentProposal(deckID: deckID, changes: changes, deckRevision: deckRevision)
    }

    public func apply(_ proposal: AgentProposal) throws {
        try db.transaction {
            guard try revision("deck", proposal.deckID) == proposal.deckRevision else {
                throw LibraryError("The deck changed. Review a new proposal.")
            }
            // BEGIN IMMEDIATE protects the revision checks and writes together.
            for change in proposal.changes {
                guard try revision("card", change.card.id) == change.revision else {
                    throw LibraryError(
                        "A card changed after the preview. No edits were saved. Propose the changes again.")
                }
                try store(change.card)
            }
        }
    }

    public func formulaDraw(for card: Flashcard) throws -> AgentFormulaDraw {
        let draft = try editDraft(for: card.id, in: card.deckID)
        guard let revision = draft.revision, draft.card == card, let formula = card.formula,
            !card.needsMediaForPractice
        else {
            throw LibraryError("This card changed or does not support a formula draw. Request a fresh question.")
        }
        return try AgentFormulaDraw(cardID: card.id, problem: formula.generate(), revision: revision)
    }

    public func validate(_ draw: AgentFormulaDraw, for card: Flashcard) throws {
        let draft = try editDraft(for: card.id, in: card.deckID)
        guard let revision = draft.revision, draft.card == card else {
            throw LibraryError("The card changed. Request a fresh question.")
        }
        try draw.validate(cardID: card.id, revision: revision)
    }

    public func checkAnswer(
        _ response: String, to id: String, multipleChoice: Bool = false,
        allowModel: Bool = true, confidence: Confidence? = nil, hintsUsed: Int = 0,
        draw: AgentFormulaDraw? = nil,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> AnswerCheck {
        guard !response.clean.isEmpty, response.count <= 4000 else {
            throw LibraryError("Provide a learner answer of 1–4,000 characters.")
        }
        let value = try card(id)
        let deck = try deck(value.deckID)
        let draft = try editDraft(for: id, in: deck.id)
        guard let revision = draft.revision, value == draft.card else {
            throw LibraryError("The card changed. Ask the question again.")
        }
        guard !value.needsMediaForPractice else {
            throw LibraryError("Open this card in Cardstock to study its diagram, image or audio.")
        }
        guard (0...(value.hints?.count ?? 0)).contains(hintsUsed) else {
            throw LibraryError("The number of hints used must match the hints available on the card.")
        }
        let outcome: WrittenAssessment.Outcome
        let method: WrittenAssessment.Source
        if let draw {
            try draw.validate(cardID: id, revision: revision)
            guard !multipleChoice else { throw LibraryError("Use a written answer for this calculation.") }
            outcome = draw.problem.accepts(response) ? .correct : .missed
            method = .direct
        } else if value.formula != nil {
            throw LibraryError(
                "Pass the draw_id shown with the question. Use get_card with prompt_only for a new draw.")
        } else if multipleChoice {
            guard QuizChoices.canUse(value) else {
                throw LibraryError("Use a written response or self-check for this card.")
            }
            outcome = response.clean == value.back.clean ? .correct : .missed
            method = .direct
        } else {
            let frontLang = deck.frontLanguage?.split(separator: "-").first
            let backLang = deck.backLanguage?.split(separator: "-").first
            let result = await WrittenAssessment.evaluate(
                card: value, answer: response, allowModel: allowModel,
                translation: frontLang != nil && backLang != nil && frontLang != backLang)
            outcome = result.outcome
            method = result.source
        }
        var detail = AttemptContext(confidence: confidence, hints: hintsUsed)
        if outcome != .correct, draw == nil { detail.mistakenFor = try matchedAnswer(response, excluding: value) }
        return AnswerCheck(
            cardID: id, written: !multipleChoice, verdict: outcome, method: method,
            revision: revision, context: detail)
    }

    public func recordAnswer(_ check: AnswerCheck, correct: Bool, at date: Date = .now) throws {
        try db.transaction {
            guard try revision("card", check.cardID) == check.revision else {
                throw LibraryError("The card changed after the answer was checked. Ask it again.")
            }
            let current = try card(check.cardID)
            var detail = check.context
            if correct { detail.mistakenFor = nil }
            let correct = correct && !check.assisted
            let event = AnswerAttempt(
                cardID: current.id, date: date, correct: correct, context: detail.isEmpty ? nil : detail)
            try put(
                event, kind: check.written ? Evidence.written.kind : Evidence.quiz.kind,
                id: event.id, parent: current.deckID, date: date, flag: correct)
        }
    }
}

/// Deterministic extraction from text the learner or agent supplies. Nothing
/// is fetched or inferred. Unstructured prose can be turned into cloze
/// prompts by supplying the exact terms to hide.
public struct SourceDrafts: Sendable {
    public let cards: [Flashcard]
    public let skippedLines: Int

    public init(
        deckID: String, source: String, text: String, category: String? = nil,
        blankTerms: [String] = []
    ) throws {
        guard !source.clean.isEmpty, source.count <= 1000, !text.clean.isEmpty, text.count <= 16_000 else {
            throw LibraryError(
                "Supply an excerpt of up to 16,000 characters and a source such as “Lecture 3, slide 8”.")
        }
        guard blankTerms.count <= 25, blankTerms.allSatisfy({ !$0.clean.isEmpty && $0.count <= 120 }) else {
            throw LibraryError("Use up to 25 nonempty blank terms of 120 characters each.")
        }
        let lines = text.split(whereSeparator: \.isNewline).map { String($0).clean }
        var skipped = 0
        var result: [Flashcard] = []
        var heading = category?.clean
        var seen = Set<String>()
        for line in lines where !line.isEmpty {
            if line.hasPrefix("#") {
                if category == nil {
                    heading = String(line.drop(while: { $0 == "#" })).clean
                }
                continue
            }
            let body = ["- ", "* ", "• "].contains(String(line.prefix(2))) ? String(line.dropFirst(2)).clean : line
            let pairs: [(String, String)]
            if blankTerms.isEmpty {
                pairs = Self.pair(from: body).map { [$0] } ?? []
            } else {
                pairs = blankTerms.compactMap { Self.blank($0.clean, in: body) }
            }
            if pairs.isEmpty { skipped += 1 }
            for (front, back) in pairs where seen.insert(front + "\u{1F}" + back).inserted {
                guard result.count < 25 else {
                    throw LibraryError("This excerpt produces more than 25 cards. Use smaller sections.")
                }
                var card = Flashcard(deckID: deckID, front: front, back: back, category: heading)
                card.source = source.clean
                result.append(card)
            }
        }
        cards = result
        skippedLines = skipped
    }

    private static func pair(from line: String) -> (String, String)? {
        var best: Range<String.Index>?
        for separator in ["\t", ": ", " — ", " – ", " - ", " => ", "? "] {
            guard let range = line.range(of: separator) else { continue }
            if let best, best.lowerBound <= range.lowerBound { continue }
            best = separator == "? " ? line.index(after: range.lowerBound)..<range.upperBound : range
        }
        guard let best else { return nil }
        let front = String(line[..<best.lowerBound]).clean
        let back = String(line[best.upperBound...]).clean
        return front.isEmpty || back.isEmpty ? nil : (front, back)
    }

    private static func blank(_ term: String, in text: String) -> (String, String)? {
        var remaining = text.startIndex..<text.endIndex
        var selections = [Range<String.Index>]()
        while let range = text.range(of: term, options: .caseInsensitive, range: remaining), !range.isEmpty {
            remaining = range.upperBound..<text.endIndex
            // Match “ion” in “an ion”, never the suffix of “solution”.
            if range.lowerBound > text.startIndex {
                let c = text[text.index(before: range.lowerBound)]
                if c.isLetter || c.isNumber { continue }
            }
            if range.upperBound < text.endIndex {
                let c = text[range.upperBound]
                if c.isLetter || c.isNumber { continue }
            }
            selections.append(range)
        }
        guard let range = selections.first, let cloze = Cloze(front: text, selections: selections) else { return nil }
        return (cloze.front, String(text[range]))
    }
}

public struct TopicMatch: Sendable {
    public enum Match: String, Sendable { case matched, partial, missing }
    public let topic: String
    public let status: Match
    public let matchingCards: Int
    public let examples: [String]
    public let missingTerms: [String]
}

public struct CardIssue: Sendable {
    public enum Kind: String, Sendable {
        case duplicate
        case conflictingAnswers = "conflicting_answers"
        case genericPrompt = "generic_prompt"
        case sameSides = "same_sides"
        case longPrompt = "long_prompt"
    }
    public let cardID: String
    public let otherID: String?
    public let kind: Kind
}

public struct DeckAudit: Sendable {
    public let scanned: Int
    public let counts: [CardIssue.Kind: Int]
    public let page: [CardIssue]
    public var total: Int { counts.values.reduce(0, +) }
}

private func subjectWords(_ text: String) -> Set<String> {
    let lower = text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    return Set(lower.split { !$0.isLetter && !$0.isNumber && $0 != "+" && $0 != "#" }.map(String.init))
}

extension Library {
    /// Compare each topic to individual cards. A match requires all of the
    /// topic's terms on the same card. Examples and reports are bounded even
    /// when scanning a large library.
    public func coverage(of topics: [String], in deckID: String) throws -> [TopicMatch] {
        guard (1...40).contains(topics.count), topics.allSatisfy({ $0.count <= 160 }) else {
            throw LibraryError("Compare 1–40 topics of up to 160 characters each.")
        }
        _ = try deck(deckID)
        let common = Set(["the", "a", "an", "in", "of", "for", "and", "to", "is", "on", "or", "at", "by", "with"])
        let terms = try topics.map { topic in
            let words = subjectWords(topic)
            guard !words.isEmpty else { throw LibraryError("Every topic must include a word or number.") }
            let key = words.subtracting(common)
            return key.isEmpty ? words : key
        }
        let wanted = Set(terms.flatMap { $0 })
        var counts = Array(repeating: 0, count: topics.count)
        var missing = terms
        var best = Array(repeating: [String](), count: topics.count)
        try db.each(
            """
            SELECT id,payload FROM objects WHERE kind='card' AND deleted=0 AND parent=?
            ORDER BY sort,id
            """, [.text(deckID)]
        ) { row in
            let card = try row.decode(1, as: Flashcard.self)
            let text = ([card.front, card.back, card.category ?? ""] + card.tags).joined(separator: " ")
            let words = subjectWords(text).intersection(wanted)
            guard !words.isEmpty else { return }
            for i in terms.indices where !terms[i].isDisjoint(with: words) {
                let absent = terms[i].subtracting(words)
                if absent.isEmpty { counts[i] += 1 }
                if absent.count < missing[i].count {
                    missing[i] = absent
                    best[i] = [row.text(0)]
                } else if absent == missing[i], best[i].count < 3 {
                    best[i].append(row.text(0))
                }
            }
        }
        return topics.indices.map { i in
            TopicMatch(
                topic: topics[i], status: counts[i] > 0 ? .matched : (best[i].isEmpty ? .missing : .partial),
                matchingCards: counts[i], examples: best[i], missingTerms: missing[i].sorted())
        }
    }

    public func audit(in deckID: String, limit: Int = 10, offset: Int = 0) throws -> DeckAudit {
        _ = try deck(deckID)
        let start = max(0, offset)
        let count = min(25, max(0, limit))
        var page: [CardIssue] = []
        var seen = [String: [String: String]]()
        var first = [String: String]()
        var scanned = 0
        var countIssues = 0
        var counts = [CardIssue.Kind: Int]()
        func flag(_ kind: CardIssue.Kind, _ id: String, _ other: String? = nil) {
            if countIssues >= start, page.count < count {
                page.append(CardIssue(cardID: id, otherID: other, kind: kind))
            }
            counts[kind, default: 0] += 1
            countIssues += 1
        }
        let generic = Set([
            "what", "what is it", "what is this", "why", "how", "which one", "define", "explain", "when", "where",
        ])
        try db.each(
            """
            SELECT payload FROM objects WHERE kind='card' AND deleted=0 AND parent=?
            ORDER BY sort,id
            """, [.text(deckID)]
        ) { row in
            let card = try row.decode(0, as: Flashcard.self)
            scanned += 1
            // A diagram can validly reuse a prompt for different masks.
            guard card.frontImage == nil, card.frontAudio == nil,
                card.backImage == nil, card.backAudio == nil, card.formula == nil
            else { return }
            let prompt = QuizChoices.key(card.front)
            let answer = QuizChoices.key(card.back)
            if let earlier = seen[prompt]?[answer] {
                flag(.duplicate, card.id, earlier)
            } else {
                if let firstID = first[prompt] {
                    flag(.conflictingAnswers, card.id, firstID)
                } else {
                    first[prompt] = card.id
                }
                seen[prompt, default: [:]][answer] = card.id
            }
            if generic.contains(prompt.trimmingCharacters(in: .punctuationCharacters)) { flag(.genericPrompt, card.id) }
            if prompt == answer { flag(.sameSides, card.id) }
            if card.front.count > 500 { flag(.longPrompt, card.id) }
        }
        return DeckAudit(scanned: scanned, counts: counts, page: page)
    }
}
