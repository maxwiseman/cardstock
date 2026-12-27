import FSRS
import Foundation

public struct LibraryError: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

public enum Theme: String, Codable, CaseIterable, Sendable {
    case iris, citrus, mint, rose, sky, sand

    public var defaultIcon: DeckIcon {
        switch self {
        case .iris: .planet
        case .citrus: .sunburst
        case .mint: .orbit
        case .rose: .globe
        case .sky: .wave
        case .sand: .spiral
        }
    }
}

public enum DeckIcon: String, Codable, CaseIterable, Sendable {
    case planet, sunburst, orbit, wave, globe, spiral
    case atom, book, bolt, leaf, formula, landmark
}

public enum Algorithm: String, Codable, CaseIterable, Sendable {
    case fsrs, halfLife

    public var label: String {
        self == .fsrs ? "FSRS 6" : "Half-life regression"
    }
}

public struct Deck: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var theme: Theme
    public var icon: DeckIcon?
    public var coverIcon: DeckIcon { icon ?? theme.defaultIcon }
    public var algorithm: Algorithm
    public var isBank: Bool
    public var frontLanguage: String?
    public var backLanguage: String?
    public var created: Date

    public init(
        id: String = UUID().uuidString, name: String, theme: Theme = .iris,
        icon: DeckIcon? = nil, algorithm: Algorithm = .fsrs, isBank: Bool = false, created: Date = .now
    ) {
        self.id = id
        self.name = name
        self.theme = theme
        self.icon = icon
        self.algorithm = algorithm
        self.isBank = isBank
        self.created = created
    }
}

public struct Flashcard: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var deckID: String
    public var front: String
    public var back: String
    public var tags: [String]
    public var category: String?
    public var distractors: [String]?
    public var answerExplanation: String?
    public var distractorExplanations: [String: String]?
    public var hints: [String]?
    public var source: String?
    public var formula: FormulaDefinition?
    public var occlusion: OcclusionMask?
    public var starred: Bool
    public var created: Date
    public var frontImage: String?
    public var backImage: String?
    public var frontAudio: String?
    public var backAudio: String?

    public init(
        id: String = UUID().uuidString, deckID: String, front: String, back: String,
        tags: [String] = [], category: String? = nil, starred: Bool = false, created: Date = .now
    ) {
        self.id = id
        self.deckID = deckID
        self.front = front
        self.back = back
        self.tags = tags
        self.category = category
        self.starred = starred
        self.created = created
    }
}

public struct DeckSummary: Identifiable, Sendable {
    public let deck: Deck
    public var id: String { deck.id }
    public let total: Int
    public let due: Int
    public let reviewed: Int
    public var unseen: Int { total - reviewed }
    public var ready: Int { due + unseen }
    public let starred: Int
    public let previews: [String]

    public init(deck: Deck, total: Int, due: Int, reviewed: Int, starred: Int, previews: [String]) {
        self.deck = deck
        self.total = total
        self.due = due
        self.reviewed = reviewed
        self.starred = starred
        self.previews = previews
    }
}

public enum Grade: Int, Codable, CaseIterable, Sendable {
    case again = 1
    case hard, good, easy
    public var label: String { String(describing: self).capitalized }
}

public struct Schedule: Codable, Sendable {
    public var due: Date
    public var memory: Card
    public var correct: Int
    public var misses: Int
    // Personalized log2 half-life intercept. The slopes are fixed priors.
    var bias: Double

    public init(now: Date = .now) {
        due = now
        memory = Card(due: now)
        correct = 0
        misses = 0
        bias = 0.5
    }

    private var halfLife: Double {
        let logDays = bias + 1.45 * sqrt(Double(correct)) - 1.6 * sqrt(Double(misses))
        return pow(2, min(8.1, max(-6.5, logDays)))
    }

    public func predictedRecall(algorithm: Algorithm, at date: Date = .now) -> Double? {
        guard let last = memory.lastReview else { return nil }
        switch algorithm {
        case .fsrs:
            guard memory.stability > 0 else { return nil }
            let fsrs = FSRS(parameters: .init(w: FSRSDefaults.defaultWv6, enableFuzz: false))
            return min(1, max(0, fsrs.getRetrievability(card: memory, now: date).number))
        case .halfLife:
            return pow(2, -max(0, date.timeIntervalSince(last)) / 86400 / halfLife)
        }
    }

    public func next(_ grade: Grade, algorithm: Algorithm, at now: Date = .now) throws -> Self {
        var result = self
        // Advance both models at every review so switching never discards prior evidence.
        let fsrs = FSRS(parameters: .init(w: FSRSDefaults.defaultWv6, enableFuzz: false))
        guard let rating = Rating(rawValue: grade.rawValue) else { throw LibraryError("Invalid grade.") }
        result.memory = try fsrs.next(card: memory, now: now, grade: rating).card
        if let last = memory.lastReview {
            let elapsed = max(0, now.timeIntervalSince(last)) / 86400
            let recall = pow(2, -elapsed / halfLife)
            let target = [0.0, 0.65, 0.9, 1.0][grade.rawValue - 1]
            result.bias = min(4, max(-4, bias + 0.7 * (target - recall)))
        }
        if grade == .again { result.misses += 1 } else { result.correct += 1 }
        switch algorithm {
        case .fsrs:
            result.due = result.memory.due
        case .halfLife:
            // Solve p = 2^(-t/h) for t at 85% recall, with a short retry on failure.
            let factor = [0.0, 0.55, 1.0, 1.65][grade.rawValue - 1]
            let seconds = result.halfLife * -log2(0.85) * factor * 86400
            result.due = now.addingTimeInterval(grade == .again ? 60 : max(600, seconds))
        }
        return result
    }
}

public struct Review: Codable, Identifiable, Sendable {
    public var id = UUID().uuidString
    public let cardID: String
    public let deckID: String
    public let grade: Grade
    public let date: Date
    public let algorithm: Algorithm
    public var context: AttemptContext? = nil
}

public struct StudyItem: Identifiable, Sendable {
    public var id: String { card.id }
    public let card: Flashcard
    public let schedule: Schedule?
    public var isDue: Bool { schedule.map { $0.due <= .now } ?? false }
    public var isReady: Bool { schedule == nil || isDue }
}

public enum CardFilter: Sendable { case all, due, starred, unseen }

public struct ImportResult: Sendable {
    public var decks: [Deck]
    public var count: Int
    public var warnings: [String]
}

extension String {
    var clean: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
