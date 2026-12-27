import Foundation
import FoundationModels

/// A deck that exists only in the composer until the learner adds it.
public struct DeckDraft: Sendable, Equatable {
    public struct Card: Sendable, Equatable, Identifiable {
        public let id: UUID
        public var front: String
        public var back: String

        public init(id: UUID = UUID(), front: String, back: String) {
            self.id = id
            self.front = front
            self.back = back
        }
    }

    public var name: String
    public var theme: Theme
    public var icon: DeckIcon
    public var cards: [Card]

    public init(name: String, theme: Theme, icon: DeckIcon, cards: [Card] = []) {
        self.name = name
        self.theme = theme
        self.icon = icon
        self.cards = cards
    }
}

/// Writes a deck from a short description using the on-device model. Each request
/// uses a new session, so a revision sees only the current deck and the change.
public enum DeckComposer {
    public static let maximumCards = 24
    public static let maximumRequest = 3_000

    /// False only when this hardware can never run the model.
    public static var isSupported: Bool {
        SystemLanguageModel.default.availability != .unavailable(.deviceNotEligible)
    }

    @Generable
    fileprivate struct Plan {
        @Guide(description: "A short, specific deck title of two to five words, without the word deck or flashcards")
        var name: String
        @Guide(
            description: """
                Cover color that suits the subject. sky: science, technology. mint: nature, health. citrus: languages, \
                food. rose: art, literature, people. sand: history, geography. iris: math, music, anything else.
                """,
            .anyOf(["sky", "mint", "citrus", "rose", "sand", "iris"]))
        var color: String
        @Guide(
            description: """
                Cover symbol. atom: chemistry, physics. leaf: biology, food. bolt: energy, computing. formula: math. \
                landmark: history, government. globe: geography, languages. book: literature, vocabulary. \
                planet: space. wave: music, sound. spiral: art, design.
                """,
            .anyOf(["atom", "leaf", "bolt", "formula", "landmark", "globe", "book", "planet", "wave", "spiral"]))
        var symbol: String
        @Guide(description: "The flashcards, from basic to advanced, each about a different fact", .maximumCount(24))
        var cards: [Entry]
    }

    @Generable
    fileprivate struct Entry {
        @Guide(description: "A question, term or foreign word with one clear answer, under 15 words")
        var front: String
        @Guide(description: "The correct answer only, as short as possible, under 20 words")
        var back: String
    }

    /// Yields the cover as soon as it is known, then again after each finished card.
    /// A half-written card is never shown.
    public static func compose(_ request: String, revising draft: DeckDraft? = nil)
        -> AsyncThrowingStream<DeckDraft, any Error>
    {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await generate(request.clean, revising: draft) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Task.isCancelled ? CancellationError() : friendly(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func generate(
        _ request: String, revising draft: DeckDraft?, yield: (DeckDraft) -> Void
    ) async throws {
        guard !request.isEmpty else { throw LibraryError("Describe what you want to learn.") }
        guard request.count <= maximumRequest else {
            throw LibraryError("Shorten your description to \(maximumRequest.formatted()) characters or fewer.")
        }
        if let reason = SuggestionMethod.unavailableReason { throw LibraryError(reason) }
        let count = draft == nil ? requestedCount(in: request) : nil
        let prompt = try prompt(request, revising: draft)
        let blank = Assembly(
            previous: draft, limit: min(count ?? maximumCards, maximumCards),
            editsCover: request.contains(/\b(?:re)?(?:name|title|call|colou?r|icon|symbol|cover|theme)/.ignoresCase()))
        do {
            try await structured(
                prompt, instructions: instructions(count: count, revising: draft), into: blank, yield: yield)
        } catch  where isBlocked(error) {
            // The default guardrails reject structured output on ordinary coursework such as
            // the causes of World War I. Apple’s permissive setting for text covers it, and
            // the model can still refuse.
            try Task.checkCancellation()
            try await plain(
                prompt, instructions: plainInstructions(count: count, revising: draft),
                title: draft?.name ?? title(from: request), into: blank, yield: yield)
        }
    }

    private static var options: GenerationOptions {
        #if compiler(>=6.4)
            GenerationOptions(samplingMode: nil, temperature: 0.4)
        #else
            GenerationOptions(sampling: nil, temperature: 0.4)
        #endif
    }

    private static func structured(
        _ prompt: String, instructions: String, into blank: Assembly, yield: (DeckDraft) -> Void
    ) async throws {
        var assembly = blank
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        let stream = session.streamResponse(to: prompt, generating: Plan.self, options: options)
        do {
            for try await snapshot in stream {
                try Task.checkCancellation()
                let plan = snapshot.content
                // Properties arrive in order, so a card is complete once the next one starts.
                guard let name = plan.name, let color = plan.color, let symbol = plan.symbol, let cards = plan.cards
                else { continue }
                let rows = cards.map { ($0.front ?? "", $0.back ?? "") }
                if let update = assembly.update(name: name, color: color, symbol: symbol, rows: rows.dropLast()) {
                    yield(update)
                }
                if let last = rows.last, isRunaway(last.0) || isRunaway(last.1) { throw Runaway() }
            }
            let plan = try await stream.collect().content
            let rows = plan.cards.map { ($0.front, $0.back) }
            if let update = assembly.update(name: plan.name, color: plan.color, symbol: plan.symbol, rows: rows[...]) {
                yield(update)
            }
        } catch  where !Task.isCancelled && !isBlocked(error) && assembly.isUsable {
            // Keep the finished cards of a new deck if the model stalls near the end.
        }
        try assembly.requireCards()
    }

    private static func plain(
        _ prompt: String, instructions: String, title: String, into blank: Assembly, yield: (DeckDraft) -> Void
    ) async throws {
        var assembly = blank
        let color = blank.previous?.theme ?? .sand
        let symbol = blank.previous?.icon ?? .landmark
        func show(_ rows: [(String, String)]) {
            if let update = assembly.update(
                name: title, color: color.rawValue, symbol: symbol.rawValue, rows: rows[...])
            {
                yield(update)
            }
        }
        let session = LanguageModelSession(
            model: SystemLanguageModel(guardrails: .permissiveContentTransformations), instructions: instructions)
        var text = ""
        do {
            for try await snapshot in session.streamResponse(to: prompt, options: options) {
                try Task.checkCancellation()
                text = snapshot.content
                show(parse(text, finished: false))
                if let line = text.split(separator: "\n").last, isRunaway(line) { throw Runaway() }
            }
            show(parse(text, finished: true))
        } catch  where !Task.isCancelled && !isBlocked(error) && assembly.isUsable {
            // See structured(_:instructions:into:yield:).
        }
        try assembly.requireCards()
    }

    private struct Runaway: Error {}

    /// The model occasionally repeats itself inside one field until it runs out of context.
    private static func isRunaway(_ text: some StringProtocol) -> Bool { text.utf8.count > 600 }

    /// Reads “front | back” lines. An unfinished last line waits for the next snapshot.
    static func parse(_ text: String, finished: Bool) -> [(String, String)] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if !finished { _ = lines.popLast() }
        return lines.compactMap { line in
            let bare = line.replacing(/^\s*(?:\d+[.)]|[-*•])\s*/, with: "")
            var parts = bare.split(separator: "|", omittingEmptySubsequences: false).map { String($0).clean }
            // Tolerate Markdown table edges.
            if parts.first == "" { parts.removeFirst() }
            if parts.last == "" { parts.removeLast() }
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
    }

    /// “Make 10 cards about the Civil War” becomes “The Civil War”.
    static func title(from request: String) -> String {
        let line =
            request.split(whereSeparator: { $0.isNewline || $0 == "." || $0 == ":" }).first.map(String.init) ?? ""
        let topic = line.replacing(
            /^(?:please\s+)?(?:(?:make|write|create|give me|i need)\s+)?(?:me\s+)?(?:(?:a|an|some|\d+)\s+)?(?:flash\s?)?(?:cards?|decks?)\s+(?:about|on|for|of|covering)\s+/
                .ignoresCase(), with: ""
        ).clean
        let words = topic.split(separator: " ").prefix(8).joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private static let rules = """
        You write accurate flashcards for a student. Each card tests one specific fact with a short answer.
        Every card has a different answer.
        """

    static func instructions(count: Int?, revising draft: DeckDraft?) -> String {
        rules + """

            Good cards:
            front "Which bone runs from the shoulder to the elbow?" back "Humerus"
            front "Derivative of sin x" back "cos x"
            Foreign vocabulary has only the word on the front and only its translation on the back:
            front "la manzana" back "apple"

            """ + goal(count: count, revising: draft)
    }

    /// Kept short. This model drops the line format and gives vague answers with longer instructions.
    static func plainInstructions(count: Int?, revising draft: DeckDraft?) -> String {
        rules + """

            Write one card per line as: question or term | answer
            Example:
            Who built the Great Pyramid of Giza? | Khufu

            """ + goal(count: count, revising: draft) + "\nWrite nothing else."
    }

    private static func goal(count: Int?, revising draft: DeckDraft?) -> String {
        if let draft {
            return """
                You will get the student’s current deck and one change to make. Return the complete deck after the change.
                Keep the name, color and symbol unless the change is about them or moves to a different topic.
                Copy the cards that the change does not affect word for word.
                Return \(draft.cards.count) cards unless the change asks for more or fewer. Never return over \(maximumCards).
                """
        }
        return "If the request includes notes, use only facts from the notes and write one card per fact.\n"
            + (count.map { "Write exactly \(min($0, maximumCards)) cards." } ?? "Write 12 cards.")
    }

    static func prompt(_ request: String, revising draft: DeckDraft?) throws -> String {
        guard let draft else { return "Make flashcards for this request:\n" + request }
        let rows = draft.cards.map { [$0.front, $0.back] }
        let data = try JSONEncoder().encode(rows)
        return """
            Current name: \(draft.name)
            Current color: \(draft.theme.rawValue)
            Current symbol: \(draft.icon.rawValue)
            Current cards as [front, back] rows:
            \(String(decoding: data, as: UTF8.self))

            Change to make: \(request)
            """
    }

    /// The number in “make 15 Spanish cards”. Years and other figures don’t count.
    static func requestedCount(in request: String) -> Int? {
        guard
            let match = request.lowercased().firstMatch(
                of: /\b(\d{1,3})\s+(?:[\p{L}\-]+\s+){0,3}?(?:flash\s?)?cards?\b/),
            let count = Int(match.1), count > 0
        else { return nil }
        return count
    }

    /// Set when a request asks for more cards than one deck draft can hold.
    public static func limitNotice(for request: String) -> String? {
        guard let count = requestedCount(in: request), count > maximumCards else { return nil }
        return "Cardstock writes up to \(maximumCards) cards at a time."
    }

    /// Turns growing snapshots into stable cards. A card keeps its ID as later cards arrive.
    struct Assembly {
        let previous: DeckDraft?
        let limit: Int
        let editsCover: Bool
        private(set) var draft: DeckDraft?

        init(previous: DeckDraft? = nil, limit: Int = DeckComposer.maximumCards, editsCover: Bool = false) {
            self.previous = previous
            self.limit = limit
            self.editsCover = editsCover
        }

        /// Returns nil when nothing visible changed.
        mutating func update(name: String, color: String, symbol: String, rows: ArraySlice<(String, String)>)
            -> DeckDraft?
        {
            let title = String(name.clean.prefix(80))
            var next = DeckDraft(
                name: title.isEmpty ? previous?.name ?? "New Deck" : title,
                theme: Theme(rawValue: color) ?? previous?.theme ?? .iris,
                icon: DeckIcon(rawValue: symbol) ?? previous?.icon ?? .book)
            var seen = Set<String>()
            for row in rows where next.cards.count < limit {
                let front = row.0.clean
                let back = row.1.clean
                guard !front.isEmpty, !back.isEmpty, seen.insert(front.lowercased()).inserted else { continue }
                let index = next.cards.count
                let id = draft.flatMap { $0.cards.indices.contains(index) ? $0.cards[index].id : nil }
                next.cards.append(.init(id: id ?? UUID(), front: front, back: back))
            }
            if let previous, !editsCover {
                // The model tends to rename a deck after any change. If the revision still opens
                // with one of the old cards, it is the same deck. Wait for a card to find out.
                guard let first = next.cards.first else { return nil }
                if previous.cards.contains(where: { $0.front == first.front }) {
                    (next.name, next.theme, next.icon) = (previous.name, previous.theme, previous.icon)
                }
            }
            guard next != draft else { return nil }
            draft = next
            return next
        }

        /// A partial revision could silently lose cards, so only a new deck may end early.
        var isUsable: Bool { previous == nil && (draft?.cards.count ?? 0) >= 4 }

        func requireCards() throws {
            guard draft?.cards.isEmpty == false else {
                throw LibraryError("No cards came back. Try describing the topic another way.")
            }
        }
    }

    private static func isBlocked(_ error: any Error) -> Bool {
        #if compiler(>=6.4)
            if #available(iOS 27, macOS 27, *), let error = error as? LanguageModelError {
                switch error {
                case .guardrailViolation, .refusal: return true
                default: return false
                }
            }
        #endif
        switch error as? LanguageModelSession.GenerationError {
        case .guardrailViolation, .refusal: return true
        default: return false
        }
    }

    private static func friendly(_ error: any Error) -> any Error {
        let blocked = LibraryError("Apple Intelligence can’t make cards about this. Try another topic.")
        let long = LibraryError("That’s too much for one deck. Try a shorter description or a smaller change.")
        let language = LibraryError("Apple Intelligence doesn’t support this language yet.")
        let busy = LibraryError("Apple Intelligence is busy. Try again in a moment.")
        if error is LibraryError { return error }
        #if compiler(>=6.4)
            if #available(iOS 27, macOS 27, *), let error = error as? LanguageModelError {
                switch error {
                case .guardrailViolation, .refusal: return blocked
                case .contextSizeExceeded: return long
                case .unsupportedLanguageOrLocale: return language
                case .rateLimited, .timeout: return busy
                default: break
                }
            }
        #endif
        if let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .guardrailViolation, .refusal: return blocked
            case .exceededContextWindowSize: return long
            case .unsupportedLanguageOrLocale: return language
            case .rateLimited, .concurrentRequests: return busy
            default: break
            }
        }
        return LibraryError("Apple Intelligence couldn’t finish this deck. Try again.")
    }
}

extension Library {
    /// Adds a composed deck and all its cards, or nothing.
    @discardableResult
    public func add(_ draft: DeckDraft, now: Date = .now) throws -> Deck {
        guard !draft.cards.isEmpty else { throw LibraryError("Add at least one card.") }
        let deck = Deck(name: draft.name, theme: draft.theme, icon: draft.icon, created: now)
        try db.transaction {
            try save(deck)
            for (index, card) in draft.cards.enumerated() {
                // Cards sort by creation date. Keep the order shown in the composer.
                try store(
                    Flashcard(
                        id: card.id.uuidString, deckID: deck.id, front: card.front, back: card.back,
                        created: now.addingTimeInterval(Double(index) / 1_000)))
            }
        }
        return deck
    }
}
