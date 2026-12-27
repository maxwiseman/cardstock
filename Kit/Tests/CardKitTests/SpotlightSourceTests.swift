import CardKit
import Foundation
import Testing

@Test func spotlightTracksContentAndRemovalsWithoutIndexingScores() throws {
    let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "Library.sqlite")
    let library = try Library(url: url)
    var deck = Deck(name: "Unit 3")
    try library.save(deck)
    var card = Flashcard(
        deckID: deck.id, front: "Define inertia.", back: "Private answer",
        tags: ["physics"], category: "Mechanics")
    try library.save(card)
    let source = try SpotlightSource(url: url)
    let first = try source.revisions()
    let rows = try source.prompts(for: [card.id])
    let prompt = try #require(rows.first)
    #expect(rows.count == 1)
    #expect(prompt.id == card.id)
    #expect(prompt.front == "Define inertia.")
    #expect(prompt.deck == "Unit 3")
    #expect(prompt.category == "Mechanics")
    #expect(prompt.tags == ["physics"])

    try library.review(card.id, grade: .good)
    #expect(try source.revisions() == first)
    deck.name = "Motion"
    try library.save(deck)
    let renamed = try source.revisions()
    #expect(renamed[card.id] != first[card.id])
    #expect(try source.decks().first?.name == "Motion")
    card.front = String(repeating: "A", count: 2_000)
    try library.save(card)
    #expect(try source.revisions()[card.id] != renamed[card.id])
    #expect(try source.prompts(for: [card.id]).first?.front.count == 1_024)

    try library.deleteCard(card.id)
    #expect(try source.revisions().isEmpty)
    #expect(try source.prompts(for: [card.id]).isEmpty)
    try library.save(Flashcard(deckID: deck.id, front: "Define force.", back: "Private answer"))
    #expect(try source.revisions().count == 1)
    try library.deleteDeck(deck.id)
    #expect(try source.decks().isEmpty)
    #expect(try source.revisions().isEmpty)
}
