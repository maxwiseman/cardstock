import Foundation
import Testing

@testable import CardKit

@Suite struct InteractionTests {
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)

    private func sample(_ mode: StudyMode) throws -> (Library, StudySession) {
        let db = try Library(url: folder.appending(path: "Study.sqlite"))
        let deck = Deck(name: "Geography")
        try db.save(deck)
        let cards = ["Paris", "Rome", "Oslo", "Tokyo"].map { name in
            var card = Flashcard(deckID: deck.id, front: "Find \(name)", back: name)
            card.distractors = ["Madrid"]
            return card
        }
        try db.saveCards(cards)
        return (db, try StudySession(library: db, mode: mode, deckID: deck.id, ids: cards.map(\.id)))
    }

    @Test func submitAndJudgeOncePerResponseEvenWhenTheGradeRepeats() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (db, session) = try sample(.write)
        #expect(session.submittedAt == nil && session.interaction == nil)
        for correct in [true, true, false, false] {
            let previous = session.interaction
            let submitted = session.submittedAt
            await session.check(correct ? session.solution : "Madrid")
            let time = try #require(session.submittedAt)
            let judgment = try #require(session.interaction)
            #expect(time != submitted && judgment.id != previous?.id)
            #expect(judgment.kind == .judgment(correct ? .correct : .missed))
            await session.check("Madrid")
            session.skip()
            #expect(session.submittedAt == time && session.interaction == judgment)
            try session.advance(grade: correct ? .good : .again)
            #expect(session.interaction == judgment)
            #expect(session.answerFeedback?.correct == correct)
        }
        #expect(try db.progress(evidence: .written).total.attempts == 4)
    }

    @Test func overridesAndSelfChecksAnnounceTheChosenResult() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (_, session) = try sample(.write)
        for correct in [true, false] {
            await session.check(correct ? "Madrid" : session.solution)
            #expect(session.interaction?.kind == .judgment(correct ? .missed : .correct))
            try session.advance(grade: correct ? .good : .again)
            #expect(session.interaction?.kind == .answer(correct))

            let submitted = session.submittedAt
            await session.check("", allowModel: false)
            #expect(session.submittedAt == submitted && session.interaction?.kind == .reveal)
            try session.advance(grade: correct ? .good : .again)
            #expect(session.interaction?.kind == .answer(correct))
        }
    }

    @Test func uncertainChecksWaitForAPersonalGrade() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try Library(url: folder.appending(path: "Study.sqlite"))
        let deck = Deck(name: "Short answers")
        try db.save(deck)
        let cards = [
            Flashcard(deckID: deck.id, front: "Where in French", back: "où"),
            Flashcard(deckID: deck.id, front: "One milliwatt", back: "1 mW"),
        ]
        try db.saveCards(cards)
        let session = try StudySession(library: db, mode: .write, deckID: deck.id, ids: cards.map(\.id))
        await session.check("ou")
        #expect(session.interaction?.kind == .judgment(.close))
        #expect(session.answerFeedback == nil)
        try session.advance(grade: .good)
        #expect(session.interaction?.kind == .answer(true))
        let saved = session.answerFeedback
        await session.check("1 MW")
        #expect(session.interaction?.kind == .judgment(.selfCheck))
        #expect(session.answerFeedback == saved)
        #expect(try db.progress(evidence: .written).total.attempts == 1)
        try session.advance(grade: .again)
        #expect(session.interaction?.kind == .answer(false))
        #expect(try db.progress(evidence: .written).total.attempts == 2)
    }

    @Test func consecutiveSkipsAreDistinctAndAnExpiredPromptIsSilent() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (db, session) = try sample(.write)
        session.skip()
        let first = try #require(session.interaction)
        session.skip()
        let second = try #require(session.interaction)
        #expect(first.kind == .skip && second.kind == .skip && first.id != second.id)
        #expect(session.submittedAt == nil && session.answerFeedback == nil)

        let deck = try #require(session.deckID)
        let test = TimedTest(count: 2, seconds: 30, types: [.written])
        let expired = try StudySession(library: db, deckID: deck, test: test, now: .now.addingTimeInterval(-60))
        await expired.check(expired.solution)
        expired.skip()
        #expect(expired.finished && expired.expiredCount == 2)
        #expect(expired.submittedAt == nil && expired.interaction == nil)
    }

    @Test func reviewOnlyAnnouncesARevealAndASavedRating() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (_, session) = try sample(.review)
        var ids = Set<UUID>()
        for grade in Grade.allCases {
            session.reveal()
            let reveal = try #require(session.interaction)
            #expect(reveal.kind == .reveal)
            session.reveal()
            #expect(session.interaction == reveal)
            try session.advance(grade: grade)
            let rating = try #require(session.interaction)
            #expect(rating.kind == .rating(grade))
            ids.formUnion([reveal.id, rating.id])
            try session.advance(grade: grade)
            #expect(session.interaction == rating)
        }
        #expect(ids.count == 2 * Grade.allCases.count)
    }

    @Test func failedReviewSaveCannotProduceARating() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (db, session) = try sample(.review)
        let id = try #require(session.current?.id)
        session.reveal()
        let reveal = try #require(session.interaction)
        try db.deleteCard(id)
        #expect(throws: LibraryError.self) { try session.advance(grade: .good) }
        #expect(session.current?.id == id && session.interaction == reveal)
    }

    @Test func practiceOnlySignalsTheReveal() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (_, session) = try sample(.practice)
        session.reveal()
        let reveal = try #require(session.interaction)
        #expect(reveal.kind == .reveal)
        try session.advance()
        #expect(session.interaction == reveal)
    }

    @Test func quizChoiceAnnouncesOnceAndIgnoresInvalidActions() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (_, session) = try sample(.quiz)
        session.reveal()
        try session.answer("Unavailable")
        #expect(session.interaction == nil)
        for correct in [false, true] {
            try session.answer(correct ? session.solution : "Madrid")
            let chosen = try #require(session.interaction)
            #expect(chosen.kind == .answer(correct))
            try session.answer(session.solution)
            try session.advance()
            #expect(session.interaction == chosen)
        }
    }
}
