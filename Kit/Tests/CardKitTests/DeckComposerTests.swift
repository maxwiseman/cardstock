import Foundation
import Testing

@testable import CardKit

@Test func composerReadsRequestedCardCounts() {
    #expect(DeckComposer.requestedCount(in: "Make 15 cards about the moon") == 15)
    #expect(DeckComposer.requestedCount(in: "20 common Spanish verbs flashcards") == 20)
    #expect(DeckComposer.requestedCount(in: "One card") == nil)
    #expect(DeckComposer.requestedCount(in: "Causes of the 1848 revolutions") == nil)
    #expect(DeckComposer.requestedCount(in: "World War II, 1939 to 1945. Make 8 cards.") == 8)
    #expect(DeckComposer.limitNotice(for: "24 cards on rivers") == nil)
    #expect(DeckComposer.limitNotice(for: "50 cards on rivers") != nil)
}

@Test func composerKeepsCardIdentityWhileStreaming() throws {
    var assembly = DeckComposer.Assembly(limit: 3)
    var update = assembly.update(name: " Rivers ", color: "sky", symbol: "globe", rows: [])
    let cover = try #require(update)
    #expect(cover.name == "Rivers" && cover.theme == .sky && cover.icon == .globe && cover.cards.isEmpty)
    update = assembly.update(name: "Rivers", color: "sky", symbol: "globe", rows: [("Longest river?", "The Nile")])
    let first = try #require(update)
    // Repeated snapshots are common and must not restart the entrance animation.
    update = assembly.update(name: "Rivers", color: "sky", symbol: "globe", rows: [("Longest river?", "The Nile")])
    #expect(update == nil)
    update = assembly.update(
        name: "Rivers", color: "sky", symbol: "globe",
        rows: [
            ("Longest river?", "The Nile"), ("longest river?", "Amazon"), ("Empty", " "),
            ("River in Paris?", "Seine"), ("River in London?", "Thames"), ("River in Rome?", "Tiber"),
        ])
    let all = try #require(update)
    #expect(all.cards.map(\.back) == ["The Nile", "Seine", "Thames"])
    #expect(all.cards[0].id == first.cards[0].id)
}

@Test func composerKeepsTheCoverOfAnEditedDeck() {
    let previous = DeckDraft(
        name: "Bones", theme: .mint, icon: .leaf, cards: [.init(front: "Upper arm?", back: "Humerus")])
    var edit = DeckComposer.Assembly(previous: previous)
    #expect(edit.update(name: "Skull", color: "sky", symbol: "atom", rows: []) == nil)
    var update = edit.update(name: "Skull", color: "sky", symbol: "atom", rows: [("Upper arm?", "Humerus")])
    #expect(update?.name == "Bones" && update?.theme == .mint && update?.icon == .leaf)

    var topic = DeckComposer.Assembly(previous: previous)
    update = topic.update(name: "Muscles", color: "rose", symbol: "atom", rows: [("Upper arm muscle?", "Biceps")])
    #expect(update?.name == "Muscles" && update?.theme == .rose)

    var rename = DeckComposer.Assembly(previous: previous, editsCover: true)
    update = rename.update(name: "My Bones", color: "teal", symbol: "bone", rows: [])
    #expect(update?.name == "My Bones" && update?.theme == .mint && update?.icon == .leaf)
}

@Test func composerReadsPlainTextCards() {
    let text = """
        Here are your cards:
        1. Where did the war begin? | Fort Sumter
        | President of the Union | Abraham Lincoln |
        A line without an answer
        General who took Atlanta | Sher
        """
    #expect(DeckComposer.parse(text, finished: false).map(\.1) == ["Fort Sumter", "Abraham Lincoln"])
    #expect(DeckComposer.parse(text + "man", finished: true).last?.1 == "Sherman")
}

@Test func composerNamesADeckFromTheRequest() {
    #expect(DeckComposer.title(from: "Make 10 cards about the Civil War") == "The Civil War")
    #expect(DeckComposer.title(from: "flashcards on WWI. Focus on dates") == "WWI")
    #expect(DeckComposer.title(from: "Causes of World War I") == "Causes of World War I")
}

@Test func composedDeckKeepsItsOrderInTheLibrary() throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let library = try Library(url: dir.appending(path: "test.sqlite"))
    var draft = DeckDraft(name: "Numbers", theme: .citrus, icon: .globe)
    draft.cards = (1...24).map { .init(front: "Card \($0)", back: "\($0)") }
    let deck = try library.add(draft)
    #expect(try library.items(deckID: deck.id).map(\.card.back) == (1...24).map(String.init))
    #expect(try library.summaries().first?.deck.icon == .globe)

    draft.cards = [.init(front: "Fine", back: "Yes"), .init(front: "Blank", back: "")]
    #expect(throws: LibraryError.self) { try library.add(draft) }
    #expect(try library.summaries().count == 1)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CARDSTOCK_TEST_MODEL"] == "1"))
func modelComposesAndRevisesADeck() async throws {
    guard SuggestionMethod.unavailableReason == nil else { return }
    var draft: DeckDraft?
    var updates = 0
    for try await next in DeckComposer.compose("8 cards on the planets of the solar system") {
        draft = next
        updates += 1
    }
    let first = try #require(draft)
    #expect((6...8).contains(first.cards.count))
    #expect(updates > 3)
    for try await next in DeckComposer.compose("Add a card about Pluto", revising: first) { draft = next }
    let revised = try #require(draft)
    #expect(revised.cards.contains { ($0.front + $0.back).localizedCaseInsensitiveContains("Pluto") })
    #expect(revised.cards.count >= first.cards.count)
    #expect(revised.name == first.name && revised.icon == first.icon)
}
