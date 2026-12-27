import Foundation
import Testing

@testable import CardKit

@Test func mathDelimiters() {
    let mixed = MathMarkup(#"Use \(x^2\) or $y$. \[\sqrt{2}\] and $$\frac{1}{2}$$"#)
    #expect(
        mixed.runs == [
            .text("Use "), .inline("x^2"), .text(" or "), .inline("y"), .text(". "),
            .display(#"\sqrt{2}"#), .text(" and "), .display(#"\frac{1}{2}"#),
        ])
    #expect(
        MathMarkup(#"[$]a_i[/$] [$$]b_i[/$$] [latex]$x$[/latex]"#).runs == [
            .inline("a_i"), .text(" "), .display("b_i"), .text(" "), .display("x"),
        ])
    for value in ["A $5 card and a $10 card", "Price $20", #"Write \$pi\$"#, #"unclosed \(x^2"#, "plain text", ""] {
        #expect(MathMarkup(value).ankiText == value)
        #expect(!MathMarkup(value).hasMath)
    }
    #expect(MathMarkup(#"A $5 entry. Solve $x^2$."#).ankiText == #"A $5 entry. Solve \(x^2\)."#)
}

@Test func formulaRoundTrip() throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = try Library(url: folder.appending(path: "Test.sqlite"))
    let deck = Deck(name: "Physics", theme: .mint, icon: .formula)
    try library.save(deck)
    let card = Flashcard(deckID: deck.id, front: #"Force $F$"#, back: #"$$F = G\frac{m_1m_2}{r^2}$$"#)
    try library.save(card)
    #expect(try library.card(card.id).back == card.back)
    let interchange = try library.exportText(deckID: deck.id)
    let copy = try #require(library.importText(interchange, name: "Reimport").decks.first)
    let read = try #require(library.items(deckID: copy.id).first?.card)
    #expect(read.front == #"Force \(F\)"#)
    #expect(read.back == #"\[F = G\frac{m_1m_2}{r^2}\]"#)
    #expect(CategorySuggestions.pattern(read) == "Formulas")
    #expect(try library.deck(deck.id).coverIcon == .formula)
    let original = Deck(name: "No icon", theme: .sky)
    let oldData = try JSONEncoder().encode(original)
    #expect(try JSONDecoder().decode(Deck.self, from: oldData).coverIcon == .wave)
}

@Test func mathAnswerChoicesPreserveCaseAndIgnoreDelimiters() throws {
    let formula = Flashcard(deckID: "test", front: "Force", back: "$$F = ma$$")
    let other = Flashcard(deckID: "test", front: "Kinetic energy", back: #"\[K = \frac12 mv^2\]"#)
    let prose = Flashcard(deckID: "test", front: "Power", back: "watts")
    #expect(QuizChoices.similarity(formula, other) != nil)
    #expect(QuizChoices.similarity(formula, prose) == nil)
    #expect(throws: LibraryError.self) { try QuizChoices.validated([#"\(F=ma\)"#], answer: formula.back) }
    #expect(try QuizChoices.validated(["$F=Ma$"], answer: formula.back) == ["$F=Ma$"])
}
