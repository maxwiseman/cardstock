import Foundation
import Observation

public enum StudyMode: String, Sendable {
    case review = "Review"
    case practice = "Practice"
    case quiz = "Quiz"
    case write = "Write"
    public var scored: Bool { self == .quiz || self == .write }
}

public enum TestQuestion: String, CaseIterable, Sendable {
    case choice = "Multiple choice"
    case written = "Written"
    case blank = "Fill in the blank"
}

public struct TimedTest: Sendable {
    public var count: Int
    public var seconds: Int
    public var types: Set<TestQuestion>
    public init(count: Int = 10, seconds: Int = 600, types: Set<TestQuestion> = Set(TestQuestion.allCases)) {
        self.count = count
        self.seconds = seconds
        self.types = types
    }
}

/// A transient study action. Two successive taps with the same outcome
/// should still be distinguishable, even in a session with mixed modes.
public struct StudyInteraction: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case reveal
        case skip
        case rating(Grade)
        case judgment(WrittenAssessment.Outcome)
        case answer(Bool)
    }

    public let id = UUID()
    public let kind: Kind
    init(_ kind: Kind) { self.kind = kind }
}

/// Each session is a bounded snapshot. Only review grades change due dates.
/// Results persist on each confirmed answer, never as a batch at dismissal.
@Observable public final class StudySession: Identifiable {
    /// Changes once per saved quiz or written response, even on consecutive
    /// identical outcomes. Showing a suggestion or moving on isn't an answer.
    public struct AnswerFeedback: Equatable, Sendable {
        public let id = UUID()
        public let correct: Bool
    }

    public private(set) var answerFeedback: AnswerFeedback?
    public private(set) var interaction: StudyInteraction?
    // A direct check can submit and finish in the same UI update.
    public private(set) var submittedAt: ContinuousClock.Instant?
    public let id = UUID().uuidString
    public private(set) var mode: StudyMode
    public let deckID: String?
    public let category: String?
    public private(set) var items = [StudyItem]()
    public private(set) var limitedByChoices = false
    public private(set) var index = 0
    public private(set) var revealed = false
    public private(set) var choices = [String]()
    public private(set) var selected: String?
    public private(set) var assessment: WrittenAssessment?
    public private(set) var response = ""
    public private(set) var missed = [StudyItem]()
    public private(set) var skipped = [StudyItem]()
    public private(set) var correct = 0
    public private(set) var deadline: Date?
    public private(set) var expiredCount = 0
    public private(set) var hintsUsed = 0
    public private(set) var confidence: Confidence?
    public private(set) var problem: FormulaProblem?
    private let library: Library
    private var optionsByCard: [String: [String]] = [:]
    private var formats: [String: StudyMode] = [:]
    private var problems: [String: FormulaProblem] = [:]
    private var attempted: Set<String> = []
    private var promptRevision = 0

    public convenience init(
        library: Library, mode: StudyMode, deckID: String?, filter: CardFilter = .all, category: String? = nil,
        search: String = ""
    ) throws {
        let poolSize = mode == .review ? 100 : 50
        let pool = try library.items(
            deckID: deckID, filter: filter, search: search,
            category: category, limit: poolSize, random: mode != .review, readyOnly: mode == .review)
        try self.init(
            library: library, mode: mode, deckID: deckID, category: category,
            queue: pool, limit: mode.scored ? 10 : pool.count,
            moreQuizItems: {
                // Sparse decks can have authored choices outside the first draw.
                // Leave explicit selections and timed tests strictly scoped.
                guard pool.count == poolSize else { return [] }
                return try library.items(
                    deckID: deckID, filter: filter, search: search, category: category,
                    limit: poolSize, random: true, excluding: pool.map(\.id), withQuizContent: true)
            })
    }

    public convenience init(library: Library, missedIn report: ProgressReport) throws {
        try self.init(
            library: library, mode: .practice, deckID: nil, ids: Array(report.missedCardIDs.prefix(50)),
            title: "Recent misses")
    }

    public convenience init(
        library: Library, mode: StudyMode, deckID: String?, ids: [String],
        title: String? = nil, comparePair: Bool = false
    ) throws {
        guard !ids.isEmpty, ids.count <= 100, Set(ids).count == ids.count else {
            throw LibraryError("Choose between 1 and 100 different cards.")
        }
        let queue = try ids.map { try library.item($0) }
        guard queue.allSatisfy({ deckID == nil || $0.card.deckID == deckID }) else {
            throw LibraryError("Select cards from this deck.")
        }
        var options: [String: QuizPrompt] = [:]
        if comparePair {
            let backs = queue.map(\.card.back)
            guard queue.count == 2, mode == .quiz, Set(backs.map(QuizChoices.key)).count == 2,
                queue.allSatisfy({ QuizChoices.canUse($0.card) && $0.card.formula == nil })
            else {
                throw LibraryError("Choose two cards with different text answers.")
            }
            for id in ids { options[id] = QuizPrompt(choices: backs, problem: nil) }
        }
        try self.init(
            library: library, mode: mode, deckID: deckID, category: title,
            queue: queue, options: options)
    }

    public convenience init(library: Library, deckID: String, test: TimedTest, now: Date = .now) throws {
        guard (1...50).contains(test.count), (30...7200).contains(test.seconds), !test.types.isEmpty else {
            throw LibraryError("Choose 1–50 questions, a time limit and at least one question type.")
        }
        let report = try library.insights(in: deckID, now: now)
        let cloze = Set(report.blanks)
        var blanks = report.blanks.shuffled()
        let general = report.allIDs.filter { !cloze.contains($0) }.shuffled()
        var choices = general
        var written = general
        var types = TestQuestion.allCases.filter(test.types.contains)
        var rows = [StudyItem]()
        var modes: [String: StudyMode] = [:]
        var options = [String: QuizPrompt]()
        // Round-robin across enabled types. Bound expensive distractor searches
        // for a large bank that has few eligible multiple-choice questions.
        var choiceBudget = max(40, test.count * 4)
        while rows.count < test.count && !types.isEmpty {
            let type = types.removeFirst()
            var found = false
            while !found {
                let id: String?
                switch type {
                case .choice: id = choiceBudget > 0 ? choices.popLast() : nil
                case .written: id = written.popLast()
                case .blank: id = blanks.popLast()
                }
                guard let id else { break }
                guard modes[id] == nil else { continue }
                let item = try library.item(id)
                if type == .choice {
                    choiceBudget -= 1
                    guard let question = try QuizPrompt.make(for: item.card, in: library) else { continue }
                    options[id] = question
                } else {
                    guard !item.card.back.isEmpty else { continue }
                }
                rows.append(item)
                modes[id] = type == .choice ? .quiz : .write
                found = true
            }
            if found { types.append(type) }
        }
        guard !rows.isEmpty else {
            throw LibraryError("No cards support these question types. Try including written answers.")
        }
        try self.init(
            library: library, mode: .quiz, deckID: deckID, category: "Timed test",
            queue: rows, options: options, modes: modes)
        deadline = now.addingTimeInterval(Double(test.seconds))
    }

    /// Keep generated values with their choices, including when a timed test
    /// prepares a question ahead of time or the learner retries a mistake.
    private struct QuizPrompt {
        let choices: [String]
        let problem: FormulaProblem?

        static func make(for card: Flashcard, in library: Library) throws -> Self? {
            let problem = try card.formula?.generate()
            let choices = try problem?.quizChoices() ?? library.choices(for: card)
            guard choices.count > 1 else { return nil }
            return Self(choices: choices, problem: problem)
        }
    }

    private init(
        library: Library, mode: StudyMode, deckID: String?, category: String?, queue: [StudyItem], limit: Int? = nil,
        options: [String: QuizPrompt] = [:], modes: [String: StudyMode] = [:],
        moreQuizItems: () throws -> [StudyItem] = { [] }
    ) throws {
        self.library = library
        self.mode = mode
        self.deckID = deckID
        self.category = category
        // Choose eligible prompts before capping the round. A card without a
        // plausible alternative must never turn into a reveal-and-rate quiz.
        let target = min(limit ?? queue.count, queue.count)
        var prompts = [StudyItem]()
        func addQuestions(from candidates: [StudyItem]) throws {
            for item in candidates {
                if prompts.count == target { break }
                let format = modes[item.id] ?? mode
                if format == .quiz {
                    guard let quiz = try options[item.id] ?? QuizPrompt.make(for: item.card, in: library) else {
                        continue
                    }
                    optionsByCard[item.id] = quiz.choices
                    problems[item.id] = quiz.problem
                } else {
                    problems[item.id] = try item.card.formula?.generate()
                }
                prompts.append(item)
                formats[item.id] = format
            }
        }
        try addQuestions(from: queue)
        if prompts.count < target { try addQuestions(from: moreQuizItems()) }
        limitedByChoices = prompts.count < target
        if limitedByChoices && prompts.isEmpty {
            throw LibraryError(
                "No multiple-choice questions were found. Add an alternative to a short text answer in Quiz & Links, or try Practice or Write."
            )
        }
        items = try library.spaced(prompts)
        prepare()
    }

    public var current: StudyItem? { items.indices.contains(index) ? items[index] : nil }
    public var finished: Bool { current == nil }
    public func problem(for id: String) -> FormulaProblem? { problems[id] }
    public var prompt: String { problem?.question ?? current?.card.front ?? "" }
    public var solution: String { problem?.answer ?? current?.card.back ?? "" }
    public var hints: [String] { current?.card.hints ?? [] }
    public var assisted: Bool { hintsUsed > 0 }
    public var isBlank: Bool { prompt.contains("[…]") || prompt.contains("[...]") }
    public var context: AttemptContext? {
        let detail = AttemptContext(confidence: confidence, hints: hintsUsed)
        return detail.isEmpty ? nil : detail
    }

    public func rateConfidence(_ rating: Confidence?) {
        if !revealed && !assisted { confidence = rating }
    }

    public func hint() {
        guard !revealed, hintsUsed < hints.count, deadline == nil else { return }
        hintsUsed += 1
    }

    @discardableResult public func expireIfNeeded(now: Date = .now) -> Bool {
        guard let deadline, now >= deadline, !finished else { return false }
        // Previous prompts were either graded or skipped. A choice on the
        // current prompt may also have been graded before the learner advances.
        let unanswered = items.dropFirst(index).filter { !attempted.contains($0.id) }
        expiredCount = unanswered.count
        missed.append(contentsOf: unanswered)
        index = items.count
        self.deadline = nil
        prepare()
        return true
    }

    public func reveal() {
        guard !mode.scored, !expireIfNeeded(), current != nil, !revealed else { return }
        revealed = true
        interaction = StudyInteraction(.reveal)
    }

    /// Set an unanswered written prompt aside for retry without logging a grade.
    public func skip() {
        guard mode == .write, !revealed, let current, !expireIfNeeded() else { return }
        skipped.append(current)
        interaction = StudyInteraction(.skip)
        moveToNextPrompt()
    }

    public func check(_ answer: String, allowModel: Bool = true, isolation: isolated (any Actor)? = #isolation) async {
        // Retry only the original response after an inference error. Never let
        // a second input change a suggestion once the answer is visible.
        let retry = canRetryAssessment(for: answer)
        guard !Task.isCancelled, mode == .write, let current, !revealed || retry, !expireIfNeeded() else { return }
        if allowModel && !answer.clean.isEmpty { submittedAt = .now }
        // Skipping the last question and retrying can show the same card
        // again before an earlier assessment has finished.
        let revision = promptRevision
        let result: WrittenAssessment
        if let problem {
            result = WrittenAssessment(problem.accepts(answer.clean) ? .correct : .missed, .direct, problem.explanation)
        } else {
            let deck = try? library.deck(current.card.deckID)
            let front = deck?.frontLanguage?.split(separator: "-").first
            let back = deck?.backLanguage?.split(separator: "-").first
            result = await WrittenAssessment.evaluate(
                card: current.card, answer: answer, allowModel: allowModel,
                translation: front != nil && back != nil && front != back)
        }
        guard !Task.isCancelled, !revealed || (retry && canRetryAssessment(for: answer)),
            promptRevision == revision, !expireIfNeeded()
        else { return }
        response = answer.clean
        assessment = result
        revealed = true
        interaction = StudyInteraction(response.isEmpty ? .reveal : .judgment(result.outcome))
    }

    private func canRetryAssessment(for answer: String) -> Bool {
        revealed && assessment?.canRetry == true && !response.isEmpty && answer.clean == response
    }

    public func answer(_ option: String) throws {
        guard mode == .quiz, !revealed, let current, choices.contains(option), !expireIfNeeded() else { return }
        let isCorrect = solution == option
        let success = isCorrect && !assisted
        try library.recordAnswer(
            current.card, correct: success, context: context, response: problem == nil ? option : nil)
        selected = option
        revealed = true
        confirmedAnswer(correct: isCorrect)
        record(current, success: success)
    }

    private func confirmedAnswer(correct: Bool) {
        answerFeedback = AnswerFeedback(correct: correct)
        // Continue just accepts a verdict that the learner already felt.
        // Overrides and manual grades still get their own feedback.
        if !response.isEmpty, let assessment,
            assessment.outcome == (correct ? .correct : .missed)
        {
            return
        }
        interaction = StudyInteraction(.answer(correct))
    }

    private func record(_ item: StudyItem, success: Bool) {
        attempted.insert(item.id)
        if success { correct += 1 } else { missed.append(item) }
    }

    public func advance(grade: Grade? = nil) throws {
        guard let current, revealed, !expireIfNeeded() else { return }
        if mode == .review {
            guard let grade else { throw LibraryError("Choose a grade to schedule this card.") }
            try library.review(current.id, grade: grade, context: context)
            interaction = StudyInteraction(.rating(grade))
            record(current, success: grade != .again)
        } else if mode == .write {
            guard let grade else { throw LibraryError("Check your answer before continuing.") }
            let success = grade != .again && !assisted
            try library.recordAnswer(
                current.card, correct: success, written: true, context: context,
                response: problem == nil ? response : nil)
            confirmedAnswer(correct: grade != .again)
            record(current, success: success)
        }
        moveToNextPrompt()
    }

    private func moveToNextPrompt() {
        index += 1
        if finished { deadline = nil }
        prepare()
    }

    public func retryMissed() {
        guard mode.scored, finished, !missed.isEmpty || !skipped.isEmpty else { return }
        items = (missed + skipped).shuffled()
        limitedByChoices = false
        missed.removeAll()
        skipped.removeAll()
        attempted.removeAll()
        index = 0
        expiredCount = 0
        correct = 0
        prepare()
    }

    private func prepare() {
        promptRevision += 1
        revealed = false
        response = ""
        assessment = nil
        selected = nil
        choices = []
        confidence = nil
        hintsUsed = 0
        problem = nil
        if let id = current?.id {
            problem = problems[id]
            if let format = formats[id] { mode = format }
            choices = optionsByCard[id]?.shuffled() ?? []
        }
    }
}
