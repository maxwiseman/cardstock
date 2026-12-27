import Foundation
import Testing

@testable import CardKit

@Suite struct StudyToolsTests {
    private func sample() throws -> (Library, Deck, [Flashcard]) {
        let dir = URL.temporaryDirectory.appending(path: "StudyTests-" + UUID().uuidString)
        let db = try Library(url: dir.appending(path: "db.sqlite"))
        let deck = Deck(name: "Physics")
        try db.save(deck)
        let pairs = [
            ("Newton’s second law", #"\(F = ma\)"#),
            ("Unit of energy", "Joule"),
            ("Unit of power", "Watt"),
            ("A mass times its […] gives momentum.", "velocity"),
        ]
        let cards = pairs.enumerated().map { i, pair in
            Flashcard(
                deckID: deck.id, front: pair.0, back: pair.1, category: i == 0 ? "Formulas" : "Vocabulary",
                created: Date.now.addingTimeInterval(-45 * 86400))
        }
        try db.saveCards(cards)
        return (db, deck, cards)
    }

    @Test func quizFeedbackTracksCommittedAnswersWithoutRepeatingOnAdvance() throws {
        let (db, deck, cards) = try sample()
        defer { try? FileManager.default.removeItem(at: db.url.deletingLastPathComponent()) }
        let quiz = try StudySession(library: db, mode: .quiz, deckID: deck.id, ids: cards[1...].map(\.id))
        #expect(quiz.answerFeedback == nil)
        try quiz.answer("A choice that is not available")
        #expect(quiz.answerFeedback == nil)
        #expect(quiz.selected == nil && !quiz.revealed)
        let wrong = try #require(quiz.choices.first { $0 != quiz.solution })
        try quiz.answer(wrong)
        let mistake = try #require(quiz.answerFeedback)
        #expect(!mistake.correct)
        #expect(quiz.revealed && quiz.selected == wrong)
        #expect(quiz.solution == cards[1].back)
        try quiz.answer(quiz.solution)
        #expect(quiz.answerFeedback == mistake)
        #expect(quiz.selected == wrong)
        try quiz.advance()
        #expect(quiz.selected == nil && !quiz.revealed)
        #expect(quiz.answerFeedback == mistake)
        try quiz.answer(quiz.solution)
        let first = try #require(quiz.answerFeedback)
        #expect(first.correct)
        #expect(quiz.revealed && quiz.selected == quiz.solution)
        try quiz.advance()
        #expect(quiz.answerFeedback == first)
        try quiz.answer(quiz.solution)
        let second = try #require(quiz.answerFeedback)
        #expect(second.correct && first.id != second.id)
        try quiz.advance()
        #expect(quiz.answerFeedback == second)
        quiz.retryMissed()
        #expect(quiz.answerFeedback == second)

        var changed = try #require(quiz.current?.card)
        changed.back = "New answer"
        try db.save(changed)
        #expect(throws: LibraryError.self) { try quiz.answer(quiz.solution) }
        #expect(quiz.selected == nil && !quiz.revealed)
        #expect(quiz.answerFeedback == second)
        #expect(try db.progress(evidence: .quiz).total.attempts == 3)
    }

    @Test func feedbackFollowsWrittenConfirmationAndStaysQuietInPractice() async throws {
        let (db, deck, cards) = try sample()
        defer { try? FileManager.default.removeItem(at: db.url.deletingLastPathComponent()) }
        let write = try StudySession(library: db, mode: .write, deckID: deck.id, ids: [cards[1].id])
        await write.check(write.solution, allowModel: false)
        #expect(write.answerFeedback == nil)
        try write.advance(grade: .again)
        #expect(write.answerFeedback?.correct == false)
        for mode in [StudyMode.review, .practice] {
            let session = try StudySession(library: db, mode: mode, deckID: deck.id)
            session.reveal()
            try session.advance(grade: .good)
            #expect(session.answerFeedback == nil)
        }
    }

    @Test func examPlanAdaptsToScoredAnswersAndLocalDates() throws {
        let (db, deck, cards) = try sample()
        defer { try? FileManager.default.removeItem(at: db.url.deletingLastPathComponent()) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 12)))
        let target = try #require(calendar.date(byAdding: .day, value: 2, to: now))
        let plan = ExamPlan(
            deckID: deck.id, target: target, categories: ["Vocabulary"], started: now, calendar: calendar)
        try db.saveExam(plan, at: now, calendar: calendar)
        let recorded = try #require(try db.exam(in: deck.id))
        #expect(recorded.daysLeft(now: now, calendar: calendar) == 3)
        var another = calendar
        another.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        #expect(another.component(.day, from: recorded.target(in: another)) == 9)
        func progress(_ seconds: TimeInterval = 60) throws -> ExamProgress {
            let value = try db.insights(in: deck.id, now: now.addingTimeInterval(seconds), calendar: calendar)
            return try #require(value.plan)
        }
        let initial = try progress()
        #expect(initial.todayLeft == 2 && initial.cardCount == 3 && initial.goal == 6)
        #expect(!initial.queue.contains(cards[0].id))
        try db.recordAnswer(cards[0], correct: true, at: now.addingTimeInterval(1))
        try db.recordAnswer(cards[1], correct: true, at: now.addingTimeInterval(2))
        try db.recordAnswer(cards[1], correct: true, written: true, at: now.addingTimeInterval(3))
        let finished = try progress()
        #expect(finished.todayLeft == 0 && finished.readyCount == 1 && finished.queue.isEmpty)
        try db.recordAnswer(cards[1], correct: false, at: now.addingTimeInterval(4))
        let missed = try progress()
        #expect(missed.todayLeft == 2 && missed.readyCount == 0 && missed.queue.first == cards[1].id)
        let tomorrow = try progress(86400)
        #expect(tomorrow.todayLeft == 3 && tomorrow.days == 2)
        try db.removeExam(in: deck.id)
        #expect(try db.exam(in: deck.id) == nil)
        #expect(try db.history(of: cards[1].id).count == 3)
    }

    @Test func notebookPreservesTheAnnotatedProblemWithoutTheLearnersAnswer() async throws {
        let (db, deck, cards) = try sample()
        defer { try? FileManager.default.removeItem(at: db.url.deletingLastPathComponent()) }
        var card = Flashcard(deckID: deck.id, front: "Double 1", back: "2")
        card.formula = FormulaDefinition(
            prompt: "Double {{n}}", expression: "2*n",
            variables: [.init(name: "n", minimum: 5, maximum: 8)])
        try db.save(card)
        let session = try StudySession(library: db, mode: .write, deckID: deck.id, ids: [card.id])
        let generated = try #require(session.problem)
        #expect(generated.question != card.front)
        let typed = "my private guess 507"
        await session.check(typed)
        try session.advance(grade: .again)
        let missed = try #require(session.missed.first)
        try db.saveNote("Scale the distance.", for: missed.id, example: session.problem(for: missed.id))
        let reopened = try Library(url: db.url)
        let saved = try #require(reopened.notes(in: deck.id).first)
        #expect(saved.example == generated)
        #expect(!String(decoding: try JSONEncoder().encode(saved), as: UTF8.self).contains(typed))
        try reopened.saveNote("Double the distance.", for: card.id)
        #expect(try db.note(for: card.id)?.example == generated)
        try reopened.saveNote("Non-formula.", for: cards[1].id, example: generated)
        #expect(try db.note(for: cards[1].id)?.example == nil)
        try reopened.saveNote("", for: card.id)
        #expect(try db.note(for: card.id) == nil)
        let old = Data(#"{"id":"abc","body":"Earlier note","date":0}"#.utf8)
        #expect(try JSONDecoder().decode(MistakeNote.self, from: old).example == nil)
    }

    @Test func confusionRequiresTwoUniqueWrongAnswersAndStoresNoDraft() async throws {
        let (db, deck, cards) = try sample()
        defer { try? FileManager.default.removeItem(at: db.url.deletingLastPathComponent()) }
        let ids = [cards[1].id, cards[2].id]
        let session = try StudySession(library: db, mode: .quiz, deckID: deck.id, ids: ids, comparePair: true)
        #expect(Set(session.choices) == ["Joule", "Watt"])
        session.rateConfidence(.certain)
        try session.answer("Watt")
        try session.answer("Watt")
        #expect(try db.insights(in: deck.id).pairs.isEmpty)
        try session.advance()
        try session.answer("Joule")
        let result = try db.insights(in: deck.id)
        #expect(result.pairs.count == 1 && result.pairs.first?.count == 2)
        #expect(result.groups[.overconfident] == [cards[1].id])
        #expect(result.confidence[.certain]?.missed == 1)
        let other = try StudySession(library: db, mode: .write, deckID: deck.id, ids: [cards[2].id])
        await other.check("Joule", allowModel: false)
        try other.advance(grade: .again)
        #expect(try db.insights(in: deck.id).pairs.first?.count == 3)
        let duplicate = Flashcard(deckID: deck.id, front: "Another question", back: "Joule")
        try db.save(duplicate)
        try db.recordAnswer(cards[2], correct: false, written: true, response: "Joule")
        #expect(try db.insights(in: deck.id).pairs.first?.count == 3)
        let raw = try db.db.query("SELECT payload FROM objects WHERE kind IN ('written','quiz')") { $0.text(0) }
        #expect(raw.allSatisfy { !$0.contains("Joule") && !$0.contains("Watt") })
        try db.deleteCard(cards[2].id)
        #expect(try db.insights(in: deck.id).pairs.isEmpty)
    }

    @Test func automaticSetsHistoryAndNotes() throws {
        let (db, deck, cards) = try sample()
        defer { try? FileManager.default.removeItem(at: db.url.deletingLastPathComponent()) }
        #expect(try db.insights(in: deck.id).groups[.neglected]?.count == 4)
        for _ in 0..<2 { try db.recordAnswer(cards[0], correct: false) }
        try db.recordAnswer(cards[1], correct: true, context: AttemptContext(confidence: .guessing))
        let facts = try db.insights(in: deck.id)
        #expect(facts.groups[.neglected]?.count == 2)
        #expect(facts.groups[.frequentMisses] == [cards[0].id])
        #expect(facts.groups[.weakFormulas] == [cards[0].id])
        #expect(facts.groups[.hesitant] == [cards[1].id])
        #expect(facts.blanks == [cards[3].id])
        try db.saveNote("  Check dimensions.  ", for: cards[0].id)
        #expect(try db.notes(in: deck.id).first?.body == "Check dimensions.")
        try db.saveNote("", for: cards[0].id)
        #expect(try db.notes(in: deck.id).isEmpty)
        let schedule = try db.review(cards[0].id, grade: .good)
        #expect(schedule.predictedRecall(algorithm: .fsrs) == 1)
        #expect(schedule.predictedRecall(algorithm: .halfLife, at: .now.addingTimeInterval(86400)) ?? 1 < 1)
        #expect(try db.history(of: cards[0].id, limit: 1).first?.grade == .good)
        #expect(try db.history(of: cards[0].id, limit: 1, offset: 1).first?.evidence == .quiz)
        let old = try db.insights(in: deck.id, now: .now.addingTimeInterval(35 * 86400))
        #expect(old.groups[.frequentMisses]?.isEmpty == true)
        #expect(old.groups[.neglected]?.count == 4)
    }

    @Test func hintUseCapsReviewsAndReservesAssistedAnswersForRetry() throws {
        let (db, deck, cards) = try sample()
        defer { try? FileManager.default.removeItem(at: db.url.deletingLastPathComponent()) }
        var card = cards[1]
        card.hints = ["An SI unit", "Begins with J"]
        try db.save(card)
        let session = try StudySession(library: db, mode: .review, deckID: deck.id, ids: [card.id])
        session.hint()
        session.hint()
        session.hint()
        #expect(session.hintsUsed == 2)
        session.reveal()
        try session.advance(grade: .easy)
        let event = try #require(try db.history(of: card.id).first)
        #expect(event.grade == .hard && event.context?.hints == 2)
        let quiz = try StudySession(
            library: db, mode: .quiz, deckID: deck.id, ids: [card.id, cards[2].id], comparePair: true)
        quiz.hint()
        try quiz.answer("Joule")
        #expect(quiz.answerFeedback?.correct == true)
        #expect(quiz.assisted && quiz.selected == quiz.solution)
        try quiz.advance()
        #expect(quiz.correct == 0 && quiz.missed.first?.id == card.id)
        #expect(!quiz.assisted)
    }

    @Test func timedTestUsesRealBlanksStopsAndKeepsScheduleUntouched() throws {
        let (db, deck, _) = try sample()
        defer { try? FileManager.default.removeItem(at: db.url.deletingLastPathComponent()) }
        let now = Date.now
        let test = try StudySession(library: db, deckID: deck.id, test: TimedTest(count: 4, seconds: 60), now: now)
        #expect(test.items.count == 4)
        #expect(test.items.contains(where: { $0.card.front.contains("[…]") }))
        #expect(Set(test.items.map(\.id)).count == 4)
        let answered = try #require(test.current)
        try test.answer(answered.card.back)
        #expect(test.correct == 1)
        let answeredFeedback = try #require(test.answerFeedback)
        #expect(!test.expireIfNeeded(now: now.addingTimeInterval(59)))
        #expect(test.expireIfNeeded(now: now.addingTimeInterval(60)))
        #expect(test.expiredCount == 3 && test.finished && test.missed.count == 3)
        #expect(test.answerFeedback == answeredFeedback)
        #expect(test.selected == nil && !test.revealed)
        #expect(try db.schedule(answered.id) == nil)
        #expect(try db.progress(deckID: deck.id, evidence: .quiz).total.attempts == 1)
        test.retryMissed()
        #expect(test.items.count == 3 && test.deadline == nil)
        let blank = try StudySession(library: db, deckID: deck.id, test: TimedTest(types: [.blank]))
        #expect(blank.mode == .write && blank.items.count == 1 && blank.isBlank)
        #expect(throws: LibraryError.self) {
            try StudySession(library: db, deckID: deck.id, test: TimedTest(types: []))
        }
    }
}
