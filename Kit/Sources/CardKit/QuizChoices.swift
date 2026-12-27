import Foundation

extension Flashcard {
    /// Choices are shuffled on every attempt. Resolve by the displayed text
    /// and only use explanations authored for this question.
    public func explanation(forAnswer answer: String) -> String? {
        let option = answer.clean
        guard !option.isEmpty else { return nil }
        let explanation: String?
        if option == back.clean {
            explanation = answerExplanation
        } else {
            guard distractors?.contains(where: { $0.clean == option }) == true else { return nil }
            explanation = distractorExplanations?[option]
        }
        guard let text = explanation?.clean, !text.isEmpty else { return nil }
        return text
    }

    /// Run after validating the options. Removing a distractor should also
    /// remove its explanation, even when that old explanation is invalid.
    mutating func normalizeExplanations() throws {
        func validated(_ raw: String?) throws -> String? {
            guard let text = raw?.clean, !text.isEmpty else { return nil }
            guard text.count <= 2_000 else {
                throw LibraryError("Keep each answer explanation to 2,000 characters or fewer.")
            }
            return text
        }
        answerExplanation = try validated(answerExplanation)
        let options = Set(distractors ?? [])
        var kept = [String: String]()
        for (answer, raw) in distractorExplanations ?? [:] {
            let key = answer.clean
            guard options.contains(key), let text = try validated(raw) else { continue }
            if let existing = kept[key], existing != text {
                throw LibraryError("Use one explanation for each alternative answer.")
            }
            kept[key] = text
        }
        distractorExplanations = kept.isEmpty ? nil : kept
    }
}

/// One undirected record per pair. Removing a link toggles it off, so a later
/// relink is possible and concurrent edits to either card remain independent.
struct CardLink: Codable {
    let a: String
    let b: String
    var id: String { a + ":" + b }

    init(_ first: String, _ second: String) {
        a = min(first, second)
        b = max(first, second)
    }
}

extension Library {
    public func relatedCards(to card: Flashcard) throws -> [Flashcard] {
        let ids = try db.query(
            """
            SELECT payload FROM objects WHERE kind='link' AND parent=? AND deleted=0 AND flag=1
            AND (json_extract(CAST(payload AS TEXT),'$.a')=? OR json_extract(CAST(payload AS TEXT),'$.b')=?)
            """, [.text(card.deckID), .text(card.id), .text(card.id)]
        ) { row in
            let pair: CardLink = try row.decode(0)
            return pair.a == card.id ? pair.b : pair.a
        }
        return try ids.compactMap { id -> Flashcard? in
            guard let value: Flashcard = try read("card", id), value.deckID == card.deckID else { return nil }
            return value
        }.sorted { $0.front.localizedStandardCompare($1.front) == .orderedAscending }
    }

    func replaceLinks(of card: Flashcard, with ids: Set<String>) throws {
        guard !ids.contains(card.id) else { throw LibraryError("Choose a different card to link.") }
        guard ids.count <= 100 else { throw LibraryError("Choose up to 100 related cards.") }
        let old = Set(try relatedCards(to: card).map(\.id))
        for id in old.symmetricDifference(ids) {
            guard let other: Flashcard = try read("card", id), other.deckID == card.deckID else {
                throw LibraryError("Related cards must be in the same deck.")
            }
            try setLink(from: card, to: id, active: ids.contains(id))
        }
    }

    func setLink(from card: Flashcard, to id: String, active: Bool) throws {
        let link = CardLink(id, card.id)
        try put(link, kind: "link", id: link.id, parent: card.deckID, date: .now, flag: active)
    }

    func spaced(_ rows: [StudyItem]) throws -> [StudyItem] {
        guard rows.count > 1 else { return rows }
        let ids = Set(rows.map(\.id))
        var neighbors: [String: Set<String>] = [:]
        let slots = Array(repeating: "?", count: ids.count).joined(separator: ",")
        try db.each(
            """
            SELECT payload FROM objects WHERE kind='link' AND deleted=0 AND flag=1
            AND json_extract(CAST(payload AS TEXT),'$.a') IN (\(slots))
            """, ids.map(Value.text)
        ) { row in
            let link: CardLink = try row.decode(0)
            guard ids.contains(link.a), ids.contains(link.b) else { return }
            neighbors[link.a, default: []].insert(link.b)
            neighbors[link.b, default: []].insert(link.a)
        }
        guard !neighbors.isEmpty else { return rows }
        // Keep due order whenever possible. Avoid the last three cards' neighbors,
        // relaxing the gap when the remainder of a small deck is all related.
        var pending = rows
        var result = [StudyItem]()
        while !pending.isEmpty {
            var next = 0
            for distance in stride(from: min(3, result.count), through: 1, by: -1) {
                let recent = result.suffix(distance)
                if let i = pending.firstIndex(where: { candidate in
                    !recent.contains { neighbors[$0.id]?.contains(candidate.id) == true }
                }) {
                    next = i
                    break
                }
            }
            result.append(pending.remove(at: next))
        }
        return result
    }

    /// Fetch alternatives independently of the session queue. Even a one-card
    /// filtered quiz can use explicitly linked cards outside the filter.
    public func choices(for card: Flashcard) throws -> [String] {
        guard QuizChoices.canUse(card) else { return [] }
        var builder = QuizChoices(card: card)
        builder.offer((card.distractors ?? []).shuffled())
        if !builder.full {
            let related = try relatedCards(to: card).filter { QuizChoices.similarity(card, $0) != nil }
            builder.offer(related.map(\.back).shuffled())
        }
        if !builder.full {
            let pool = try items(
                deckID: card.deckID, category: card.category ?? "", limit: 40, random: true, excluding: [card.id])
            let ranked = pool.map(\.card)
                .compactMap { other -> (String, Int)? in
                    guard let rank = QuizChoices.similarity(card, other) else { return nil }
                    return (other.back, rank)
                }.sorted { $0.1 > $1.1 }
            builder.offer(ranked.map(\.0))
        }
        return builder.options
    }
}

struct QuizChoices {
    private let card: Flashcard
    private var wrong = [String]()
    private var seen: Set<String>
    var full: Bool { wrong.count == 3 }
    var options: [String] { wrong.isEmpty ? [] : (wrong + [card.back]).shuffled() }

    init(card: Flashcard) {
        self.card = card
        seen = [Self.key(card.back)]
    }

    static func key(_ text: String) -> String {
        let markup = MathMarkup(text)
        if markup.hasMath {
            // Keep variables case sensitive but ignore presentation-only
            // wrappers. Never offer the same expression twice.
            return markup.runs.map { part in
                switch part {
                case .text(let words): words.clean.lowercased()
                case .inline(let expression), .display(let expression):
                    "$" + expression.filter { !$0.isWhitespace } + "$"
                }
            }.joined()
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func validated(_ values: [String], answer: String) throws -> [String]? {
        var set: Set<String> = [key(answer)]
        let clean = values.map(\.clean).filter { !$0.isEmpty }
        guard clean.count <= 12 else { throw LibraryError("Use up to 12 alternative answers.") }
        for item in clean {
            guard item.count <= 300 else {
                throw LibraryError("Keep each alternative answer to 300 characters or fewer.")
            }
            guard set.insert(key(item)).inserted else {
                throw LibraryError("Each alternative must be different from the answer and from the other choices.")
            }
        }
        return clean.isEmpty ? nil : clean
    }

    mutating func offer(_ candidates: [String]) {
        for candidate in candidates {
            if full { break }
            if seen.insert(Self.key(candidate)).inserted { wrong.append(candidate) }
        }
    }

    static func canUse(_ card: Flashcard) -> Bool {
        !card.back.isEmpty && card.back.count <= 300 && (card.backImage == nil || card.occlusion != nil)
            && card.backAudio == nil && card.formula == nil
    }

    /// Reject glaring mismatches rather than padding every quiz to four options.
    static func similarity(_ card: Flashcard, _ other: Flashcard) -> Int? {
        let separateLabels = card.occlusion != nil && other.occlusion != nil && card.occlusion != other.occlusion
        guard canUse(other), separateLabels || key(other.front) != key(card.front), key(other.back) != key(card.front)
        else {
            return nil
        }
        let a = card.back
        let b = other.back
        let usesMath = MathMarkup(a).hasMath
        guard usesMath == MathMarkup(b).hasMath else { return nil }
        let common = Set(card.tags).intersection(other.tags).count
        if usesMath {
            return 15 * common - abs(a.count - b.count)
        }
        let aNumeric = a.contains(where: \.isNumber)
        guard aNumeric == b.contains(where: \.isNumber) else { return nil }
        if a.allSatisfy(\.isNumber) || b.allSatisfy(\.isNumber) {
            guard a.allSatisfy(\.isNumber), b.allSatisfy(\.isNumber), abs(a.count - b.count) <= 1 else { return nil }
        }
        let wordsA = a.split(whereSeparator: \.isWhitespace).count
        let wordsB = b.split(whereSeparator: \.isWhitespace).count
        guard max(wordsA, wordsB) <= max(3, 2 * min(wordsA, wordsB)),
            max(a.count, b.count) <= max(12, 3 * min(a.count, b.count))
        else { return nil }
        return 15 * common - abs(wordsA - wordsB) * 3 - abs(a.count - b.count)
    }
}
