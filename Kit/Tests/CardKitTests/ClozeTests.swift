import Foundation
import Testing

@testable import CardKit

@Suite struct ClozeTests {
    @Test func textSelectionPreservesSpacingAndUnicode() throws {
        let text = "A 🇫🇷 café serves café au lait."
        let selected = try #require(text.range(of: " café au "))
        let blank = try #require(Cloze(front: text, selections: [selected]))
        #expect(blank.front == "A 🇫🇷 café serves […] lait.")
        #expect(blank.answer == "café au")
        #expect(blank.front[blank.insertion...] == " lait.")
        #expect(!blank.replacesAnswer)
        #expect(blank.originalFront == text)
    }

    @Test func multiSelectionAndRepeatedEditsKeepPromptOrder() throws {
        let sentence = "The colors are red, orange and blue."
        let red = try #require(sentence.range(of: "red"))
        let blue = try #require(sentence.range(of: "blue"))
        let first = try #require(Cloze(front: sentence, selections: [blue, red]))
        #expect(first.front == "The colors are […], orange and […].")
        #expect(first.answer == "red, blue")
        let orange = try #require(first.front.range(of: "orange"))
        let second = try #require(
            Cloze(front: first.front, back: first.answer, selections: [orange], previous: first))
        #expect(second.front == "The colors are […], […] and […].")
        #expect(second.answer == "red, orange, blue")
        #expect(!second.replacesAnswer)
        #expect(second.originalBack == "red, blue")
        #expect(Cloze(front: first.front, back: "edited", selections: [orange], previous: first) == nil)
        let marker = try #require(first.front.range(of: "…"))
        #expect(Cloze(front: first.front, back: first.answer, selections: [marker], previous: first) == nil)
    }

    @Test func accidentalErasuresAreAvoided() throws {
        let sentence = "Earth has a moon."
        let range = try #require(sentence.range(of: "Earth"))
        let blank = try #require(Cloze(front: sentence, back: "A planet", selections: [range]))
        #expect(blank.replacesAnswer)
        #expect(blank.originalBack == "A planet")
        #expect(Cloze(front: sentence, back: "Earth", selections: [range])?.replacesAnswer == false)
        #expect(Cloze(front: sentence, selections: [range, range]) == nil)
        #expect(Cloze(front: sentence, selections: [sentence.startIndex..<sentence.endIndex]) == nil)
        #expect(Cloze(front: sentence, selections: [sentence.endIndex..<sentence.endIndex]) == nil)
        let space = try #require(sentence.range(of: " "))
        #expect(Cloze(front: sentence, selections: [space]) == nil)
        #expect(Cloze(front: "Hi", selections: [range]) == nil)
    }

    @Test func wholeEquationIsAnAnswerAndPartialTexIsProtected() throws {
        let text = #"Mass and energy are related by \(E = mc^2\)."#
        let full = try #require(text.range(of: #"\(E = mc^2\)"#))
        let partial = try #require(text.range(of: "mc^2"))
        let blank = try #require(Cloze(front: text, selections: [full]))
        #expect(blank.front == "Mass and energy are related by […].")
        #expect(blank.answer == #"\(E = mc^2\)"#)
        #expect(Cloze(front: text, selections: [partial]) == nil)
    }

    @Test func blankHintsAndReferenceSurviveSaving() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try Library(url: dir.appending(path: "cards.sqlite"))
        let deck = Deck(name: "Geography")
        try db.save(deck)
        let sentence = "France’s capital is Paris."
        let selection = try #require(sentence.range(of: "Paris"))
        let blank = try #require(Cloze(front: sentence, selections: [selection]))
        var card = Flashcard(deckID: deck.id, front: blank.front, back: blank.answer)
        card.hints = [" On the Seine ", "", "Starts with P"]
        card.source = " Lecture 1, slide 4  "
        try db.commit(card)
        let stored = try db.card(card.id)
        #expect(stored.hints == ["On the Seine", "Starts with P"])
        #expect(stored.source == "Lecture 1, slide 4")
        #expect(stored.front == "France’s capital is […].")
        let result = await WrittenAssessment.evaluate(card: stored, answer: "Paris", allowModel: false)
        #expect(result.outcome == .correct)
        card.hints = Array(repeating: "Hint", count: 6)
        #expect(throws: LibraryError.self) { try db.commit(card) }
        card.hints = [String(repeating: "x", count: 301)]
        #expect(throws: LibraryError.self) { try db.commit(card) }
        card.hints = []
        card.source = String(repeating: "x", count: 1001)
        #expect(throws: LibraryError.self) { try db.commit(card) }
        #expect(try db.card(card.id) == stored)
        card.source = " "
        try db.commit(card)
        #expect(try db.card(card.id).hints == nil)
        #expect(try db.card(card.id).source == nil)
    }
}
