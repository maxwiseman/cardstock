import Foundation
import Testing

@testable import CardKit

struct AnswerExplanationTests {
    private func temporary(_ body: (Library, Flashcard) throws -> Void) throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try Library(url: root.appending(path: "Quiz.sqlite"))
        let deck = Deck(id: "cities", name: "Capitals")
        try library.save(deck)
        try body(library, Flashcard(deckID: deck.id, front: "Capital of Australia?", back: "Canberra"))
    }

    @Test func legacyCardsAndPersistentRoundTrip() throws {
        try temporary { db, _ in
            let legacy = Data(
                """
                {"id":"legacy","deckID":"cities","front":"Capital of Australia?","back":"Canberra",
                 "tags":[],"distractors":["Sydney","Perth"],"starred":false,"created":0}
                """.utf8)
            try db.write(
                Change(kind: "card", id: "legacy", parent: "cities", stamp: 0, sort: 0, flag: false, payload: legacy))
            var card = try db.card("legacy")
            #expect(card.answerExplanation == nil && card.distractorExplanations == nil)
            #expect(card.explanation(forAnswer: "Canberra") == nil)
            card.answerExplanation = "  Canberra was selected in 1908.\n"
            card.distractorExplanations = [" Sydney ": "  State capital of New South Wales. ", "Perth": "\n"]
            try db.commit(card)
            let reopened = try Library(url: db.url).card("legacy")
            #expect(reopened.answerExplanation == "Canberra was selected in 1908.")
            #expect(reopened.distractorExplanations == ["Sydney": "State capital of New South Wales."])
            #expect(reopened.explanation(forAnswer: " Canberra\n") == reopened.answerExplanation)
            #expect(reopened.explanation(forAnswer: "  Sydney ") == "State capital of New South Wales.")
            #expect(reopened.explanation(forAnswer: "sydney") == nil)
            #expect(reopened.explanation(forAnswer: "Perth") == nil)
            let payload = try #require(db.pending().first { $0.id == "legacy" }?.payload)
            #expect(try JSONDecoder().decode(Flashcard.self, from: payload) == reopened)
        }
    }

    @Test func removingOptionsDropsStaleAndBlankExplanations() throws {
        try temporary { db, example in
            var card = example
            card.distractors = ["Sydney", "Perth"]
            card.answerExplanation = "A planned capital."
            card.distractorExplanations = ["Sydney": "New South Wales", "Perth": "Western Australia"]
            try db.save(card)
            card = try db.card(card.id)
            card.distractors = ["Perth", "Hobart"]
            #expect(card.explanation(forAnswer: "Sydney") == nil)
            card.distractorExplanations?["Sydney"] = String(repeating: "x", count: 2_001)
            card.distractorExplanations?["Hobart"] = "   "
            card.answerExplanation = "\n "
            try db.save(card)
            card = try db.card(card.id)
            #expect(card.answerExplanation == nil)
            #expect(card.distractorExplanations == ["Perth": "Western Australia"])
            card.distractors = []
            try db.save(card)
            #expect(try db.card(card.id).distractorExplanations == nil)
        }
    }

    @Test func validatesTrimmedLengthAndRejectsConflictingKeys() throws {
        try temporary { db, example in
            var card = example
            let limit = String(repeating: "é", count: 2_000)
            card.distractors = [" Sydney "]
            card.answerExplanation = " \(limit) "
            card.distractorExplanations = [" Sydney ": "\n\(limit)\n"]
            try db.save(card)
            let original = try db.card(card.id)
            #expect(original.answerExplanation == limit)
            #expect(original.distractorExplanations == ["Sydney": limit])
            card.answerExplanation = limit + "x"
            #expect(throws: LibraryError.self) { try db.save(card) }
            card.answerExplanation = nil
            card.distractorExplanations = ["Sydney": limit + "x"]
            #expect(throws: LibraryError.self) { try db.save(card) }
            card.distractorExplanations = ["Sydney": "One reason", " Sydney": "Another reason"]
            #expect(throws: LibraryError.self) { try db.save(card) }
            #expect(try db.card(card.id) == original)
        }
    }

    @Test func selectionAndRetryFollowTheOptionText() throws {
        try temporary { db, example in
            var card = example
            let reasons = ["Sydney": "New South Wales", "Perth": "Western Australia", "Hobart": "Tasmania"]
            card.distractors = Array(reasons.keys)
            card.answerExplanation = "The national capital."
            card.distractorExplanations = reasons
            try db.save(card)
            let session = try StudySession(library: db, mode: .quiz, deckID: card.deckID, ids: [card.id])
            let choices = Set(reasons.keys).union([card.back])
            #expect(Set(session.choices) == choices)
            for choice in session.choices {
                let expected = choice == card.back ? card.answerExplanation : reasons[choice]
                #expect(session.current?.card.explanation(forAnswer: choice) == expected)
            }
            let wrong = try #require(session.choices.first { $0 != card.back })
            try session.answer(wrong)
            try session.answer(card.back)
            let selected = try #require(session.selected)
            #expect(selected == wrong)
            #expect(session.current?.card.explanation(forAnswer: selected) == reasons[wrong])
            try session.advance()
            session.retryMissed()
            #expect(!session.revealed && session.selected == nil && Set(session.choices) == choices)
            try session.answer(card.back)
            let retry = try #require(session.selected)
            #expect(session.current?.card.explanation(forAnswer: retry) == card.answerExplanation)
            #expect(session.correct == 1)
        }
    }

    @Test func fallbackNeverBorrowsAnExplanation() throws {
        try temporary { db, example in
            var card = example
            card.answerExplanation = "The national capital."
            card.distractors = ["Sydney"]
            var other = Flashcard(deckID: card.deckID, front: "Capital of Austria?", back: "Vienna")
            other.answerExplanation = "Capital of Austria."
            try db.save(other)
            try db.commit(card, related: [other.id])
            let session = try StudySession(library: db, mode: .quiz, deckID: card.deckID, ids: [card.id])
            #expect(session.choices.contains("Vienna"))
            try session.answer("Vienna")
            #expect(session.current?.card.explanation(forAnswer: "Vienna") == nil)
            #expect(session.current?.card.explanation(forAnswer: "Sydney") == nil)
            #expect(session.current?.card.explanation(forAnswer: card.back) == card.answerExplanation)
        }
    }
}
