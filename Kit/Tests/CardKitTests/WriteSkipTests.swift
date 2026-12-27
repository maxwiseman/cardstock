import Foundation
import Testing

@testable import CardKit

struct WriteSkipTests {
    private func sample() throws -> (Library, Deck, [Flashcard]) {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let db = try Library(url: folder.appending(path: "Write.sqlite"))
        let deck = Deck(name: "Test")
        try db.save(deck)
        let cards = (1...4).map { n in
            var card = Flashcard(deckID: deck.id, front: "Question \(n)", back: "Answer \(n)")
            card.distractors = ["Alternative \(n)"]
            card.hints = ["Hint \(n)"]
            return card
        }
        try db.saveCards(cards)
        return (db, deck, cards)
    }

    @Test func allSkippedRetriesUseTheSameGeneratedProblemWithoutRecording() throws {
        let (db, deck, cards) = try sample()
        defer { try? FileManager.default.removeItem(at: db.url.deletingLastPathComponent()) }
        var formula = cards[0]
        formula.formula = FormulaDefinition(
            prompt: "Double {{n}}", expression: "2*n", variables: [.init(name: "n", minimum: 2, maximum: 100)])
        try db.save(formula)
        let schedule = try db.review(formula.id, grade: .good)
        let ids = [formula.id, cards[1].id]
        let session = try StudySession(library: db, mode: .write, deckID: deck.id, ids: ids)
        let problem = try #require(session.problem)
        session.rateConfidence(.certain)
        session.hint()
        session.skip()
        #expect(session.current?.id == ids[1] && session.problem == nil)
        #expect(session.context == nil && !session.revealed && session.response.isEmpty)
        session.retryMissed()
        #expect(session.index == 1 && session.skipped.count == 1)
        session.skip()
        session.skip()
        #expect(session.finished && session.skipped.map(\.id) == ids)
        #expect(session.missed.isEmpty && session.correct == 0 && session.answerFeedback == nil)
        session.retryMissed()
        #expect(session.index == 0 && Set(session.items.map(\.id)) == Set(ids))
        #expect(session.skipped.isEmpty && session.missed.isEmpty && !session.revealed)
        if session.current?.id != formula.id { session.skip() }
        #expect(session.problem == problem)
        #expect(try db.schedule(formula.id)?.due == schedule.due)
        #expect(try db.history(of: formula.id).map(\.evidence) == [.review])
        #expect(try db.history(of: cards[1].id).isEmpty)
        #expect(try db.progress(evidence: .written).total.attempts == 0)
    }

    @Test func skipOnlyAcceptsUnrevealedWrittenPrompts() async throws {
        let (db, deck, cards) = try sample()
        defer { try? FileManager.default.removeItem(at: db.url.deletingLastPathComponent()) }
        let ids = [cards[0].id, cards[1].id]
        for mode in [StudyMode.practice, .review, .quiz] {
            let session = try StudySession(library: db, mode: mode, deckID: deck.id, ids: ids)
            session.skip()
            #expect(session.index == 0 && session.skipped.isEmpty && session.answerFeedback == nil)
        }
        let session = try StudySession(library: db, mode: .write, deckID: deck.id, ids: ids)
        await session.check(session.solution, allowModel: false)
        session.skip()
        #expect(session.revealed && session.index == 0 && session.skipped.isEmpty)
        #expect(session.answerFeedback == nil && session.assessment?.outcome == .correct)
        try session.advance(grade: .good)
        let feedback = try #require(session.answerFeedback)
        session.skip()
        #expect(session.finished && session.correct == 1 && session.skipped.map(\.id) == [ids[1]])
        #expect(session.answerFeedback == feedback && session.missed.isEmpty)
        #expect(try db.history(of: ids[1]).isEmpty)
        #expect(try db.schedule(ids[1]) == nil)
        #expect(try db.progress(evidence: .written).total.attempts == 1)
    }

    @Test func timedMixedTestSeparatesSkipsMissesAndUnansweredPrompts() throws {
        let (db, deck, _) = try sample()
        defer { try? FileManager.default.removeItem(at: db.url.deletingLastPathComponent()) }
        let now = Date.now
        let test = TimedTest(count: 4, seconds: 60, types: [.choice, .written])
        let session = try StudySession(library: db, deckID: deck.id, test: test, now: now)
        let ids = session.items.map(\.id)
        try #require(ids.count == 4)
        let wrong = try #require(session.choices.first { $0 != session.solution })
        try session.answer(wrong)
        try session.advance()
        let first = session.answerFeedback
        #expect(session.mode == .write)
        session.skip()
        #expect(session.answerFeedback == first && session.current?.id == ids[2])
        try session.answer(session.solution)
        let last = session.answerFeedback
        #expect(session.expireIfNeeded(now: now.addingTimeInterval(60)))
        #expect(!session.expireIfNeeded(now: now.addingTimeInterval(61)))
        #expect(session.expiredCount == 1 && session.finished && session.correct == 1)
        #expect(session.skipped.map(\.id) == [ids[1]])
        #expect(session.missed.map(\.id) == [ids[0], ids[3]])
        #expect(session.answerFeedback == last && session.deadline == nil)
        #expect(try db.history(of: ids[1]).isEmpty)
        #expect(try db.history(of: ids[3]).isEmpty)
        #expect(try db.progress(evidence: .quiz).total.attempts == 2)
        #expect(try db.progress(evidence: .written).total.attempts == 0)
        session.retryMissed()
        #expect(session.items.count == 3 && Set(session.items.map(\.id)) == [ids[0], ids[1], ids[3]])
        #expect(session.skipped.isEmpty && session.missed.isEmpty && session.correct == 0)
        #expect(session.expiredCount == 0 && session.deadline == nil && !session.revealed)
    }

    @Test func expiredAndUnconfirmedWritesProduceNoEvidence() async throws {
        let (db, deck, _) = try sample()
        defer { try? FileManager.default.removeItem(at: db.url.deletingLastPathComponent()) }
        let test = TimedTest(count: 2, seconds: 60, types: [.written])
        let timedOut = try StudySession(library: db, deckID: deck.id, test: test, now: .now.addingTimeInterval(-120))
        timedOut.skip()
        #expect(timedOut.finished && timedOut.skipped.isEmpty && timedOut.expiredCount == 2)
        let session = try StudySession(library: db, deckID: deck.id, test: test)
        session.skip()
        await session.check(session.solution, allowModel: false)
        #expect(session.revealed)
        #expect(session.expireIfNeeded(now: .distantFuture))
        #expect(session.missed.count == 1 && session.skipped.count == 1 && session.expiredCount == 1)
        #expect(session.missed.first?.id != session.skipped.first?.id)
        #expect(session.response.isEmpty && session.assessment == nil && session.answerFeedback == nil)
        #expect(try db.progress(evidence: .written).total.attempts == 0)
        #expect(try db.progress().total.attempts == 0)
    }
}
