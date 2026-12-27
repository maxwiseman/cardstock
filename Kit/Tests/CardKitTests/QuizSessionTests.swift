import Foundation
import Testing

@testable import CardKit

struct QuizSessionTests {
    private func withDeck(_ test: (Library, Deck) throws -> Void) throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try Library(url: folder.appending(path: "Quiz.sqlite"))
        let deck = Deck(name: "Spaceflight")
        try db.save(deck)
        try test(db, deck)
    }

    private func requireChoices(_ quiz: StudySession) throws {
        let card = try #require(quiz.current?.card)
        #expect(quiz.mode == .quiz)
        try #require((2...4).contains(quiz.choices.count))
        #expect(Set(quiz.choices.map(QuizChoices.key)).count == quiz.choices.count)
        #expect(quiz.choices.contains(card.back))
        let interaction = quiz.interaction
        quiz.reveal()
        try quiz.advance(grade: .easy)
        #expect(quiz.current?.id == card.id && !quiz.revealed && quiz.selected == nil)
        #expect(quiz.interaction == interaction)
    }

    @Test(arguments: [false, true])
    func mixedQuizStaysMultipleChoiceThroughRetry(explicitIDs: Bool) throws {
        try withDeck { db, deck in
            func prompt(_ front: String, _ back: String, category: String = "Missions", starred: Bool = true)
                -> Flashcard
            {
                Flashcard(deckID: deck.id, front: front, back: back, category: category, starred: starred)
            }
            let first = prompt("Apollo 11", "1969")
            let second = prompt("Apollo 13", "1970")
            let unmatched = prompt("Apollo 11 commander", "Armstrong")
            let long = prompt("Apollo program summary", String(repeating: "x", count: 301))
            var otherCategory = prompt("Apollo 7", "1968", category: "Other")
            otherCategory.distractors = ["1967"]
            try db.saveCards([
                first, second, unmatched, long, otherCategory,
                prompt("Apollo 17", "1972", starred: false),
                prompt("Sputnik", "1957"),
            ])
            try db.review(first.id, grade: .good, at: .now.addingTimeInterval(-3600))
            let scheduled = try #require(try db.schedule(first.id))
            let quiz: StudySession
            if explicitIDs {
                quiz = try StudySession(
                    library: db, mode: .quiz, deckID: deck.id, ids: [long.id, second.id, unmatched.id, first.id])
                #expect(quiz.items.map(\.id) == [second.id, first.id])
            } else {
                quiz = try StudySession(
                    library: db, mode: .quiz, deckID: deck.id, filter: .starred, category: "Missions", search: "Apollo")
                #expect(Set(quiz.items.map(\.id)) == [first.id, second.id])
            }
            try #require(quiz.items.count == 2)
            #expect(quiz.limitedByChoices)
            for item in quiz.items {
                try requireChoices(quiz)
                let wrong = try #require(quiz.choices.first { $0 != quiz.solution })
                try quiz.answer(item.id == first.id ? wrong : quiz.solution)
                try quiz.advance()
            }
            #expect(quiz.finished && quiz.correct == 1 && quiz.missed.map(\.id) == [first.id])
            quiz.retryMissed()
            #expect(quiz.items.map(\.id) == [first.id])
            #expect(!quiz.limitedByChoices)
            try requireChoices(quiz)
            try quiz.answer(quiz.solution)
            try quiz.advance()
            #expect(quiz.finished && quiz.correct == 1 && quiz.missed.isEmpty)

            let results = try db.progress(deckID: deck.id, evidence: .quiz).total
            #expect(results.attempts == 3 && results.correct == 2)
            #expect(try db.progress(evidence: .review).total.attempts == 1)
            #expect(try db.progress(evidence: .written).total.attempts == 0)
            #expect(try db.latestEvidence(deckID: deck.id) == .quiz)
            #expect(try db.history(of: first.id).map(\.evidence) == [.quiz, .quiz, .review])
            #expect(try db.history(of: second.id).map(\.evidence) == [.quiz])
            #expect(try db.schedule(first.id)?.due == scheduled.due)
            #expect(try db.schedule(second.id) == nil)
            #expect(try db.history(of: unmatched.id).isEmpty)
            #expect(try db.history(of: long.id).isEmpty)
        }
    }

    @Test func insufficientDistinctOptionsCannotStartAQuiz() throws {
        try withDeck { db, deck in
            let one = Flashcard(deckID: deck.id, front: "First lunar landing", back: "Apollo 11")
            let duplicate = Flashcard(deckID: deck.id, front: "Aldrin's lunar mission", back: "APOLLO  11")
            try db.saveCards([one, duplicate])
            #expect(throws: LibraryError.self) {
                try StudySession(library: db, mode: .quiz, deckID: deck.id)
            }
            #expect(throws: LibraryError.self) {
                try StudySession(library: db, mode: .quiz, deckID: deck.id, ids: [one.id])
            }
            #expect(try db.latestEvidence() == nil)
            #expect(try db.items(filter: .unseen).count == 2)
        }
    }

    @Test func sparseQuestionBankFindsAuthoredQuestionsWithinFilters() throws {
        try withDeck { db, deck in
            func question(_ name: String, category: String = "Physics", starred: Bool = true) -> Flashcard {
                var value = Flashcard(
                    deckID: deck.id, front: name, back: "42", category: category, starred: starred)
                value.distractors = ["21"]
                return value
            }
            let long = (1...160).map { n in
                Flashcard(
                    deckID: deck.id, front: "Speed essay \(n)", back: String(repeating: "x", count: 301),
                    category: "Physics", starred: true)
            }
            let eligible = question("Speed of train")
            var formula = question("Speed of car")
            formula.distractors = nil
            formula.formula = FormulaDefinition(
                prompt: "Speed over {{d}} metres in two seconds?", expression: "d / 2",
                variables: [.init(name: "d", minimum: 10, maximum: 20)], unit: "m/s")
            try db.saveCards(
                long + [
                    eligible, formula, question("Distance"), question("Speed", starred: false),
                    question("Speed", category: "Other"),
                ])
            let session = try StudySession(
                library: db, mode: .quiz, deckID: deck.id, filter: .starred, category: "Physics", search: "Speed")
            #expect(session.items.count == 2)
            #expect(session.limitedByChoices)
            #expect(Set(session.items.map(\.id)) == [eligible.id, formula.id])
            #expect(session.problem(for: formula.id) != nil)
            #expect(throws: LibraryError.self) {
                try StudySession(library: db, mode: .quiz, deckID: deck.id, ids: Array(long.prefix(50).map(\.id)))
            }
        }
    }

    @Test func tenQuestionLimitAppliesAfterCheckingEligibility() throws {
        try withDeck { db, deck in
            // The complete pool fits in one sample. Exactly ten cards are eligible in any order.
            let eligible = (1...10).map { i in
                var card = Flashcard(deckID: deck.id, front: "Mission \(i)", back: "Year \(1960 + i)")
                card.distractors = ["Year \(1980 + i)"]
                return card
            }
            let unusable = (1...12).map { i in
                Flashcard(deckID: deck.id, front: "Description \(i)", back: String(repeating: "x", count: 301))
            }
            try db.saveCards(unusable + eligible)
            let quiz = try StudySession(library: db, mode: .quiz, deckID: deck.id)
            #expect(quiz.items.count == 10)
            #expect(!quiz.limitedByChoices)
            #expect(Set(quiz.items.map(\.id)) == Set(eligible.map(\.id)))
            for _ in 0..<10 {
                try requireChoices(quiz)
                try quiz.answer(quiz.solution)
                try quiz.advance()
            }
            #expect(quiz.finished && quiz.correct == 10)
        }
    }
}
