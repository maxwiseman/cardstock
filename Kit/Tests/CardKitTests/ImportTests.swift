import Foundation
import Testing

@testable import CardKit

private let history = """
    Front,Back,Tags,Category
    First lunar landing,1969,moon,
    Define republic,A form of government,civics,
    Who wrote Hamlet?,William Shakespeare,plays,
    Capital of France,Paris,europe,
    Work,W = Fd,physics,
    When was the test?,1983,,Keep Me
    Custom,Something,Topic::World_History,
    The Italian artist who painted the Mona Lisa,Leonardo da Vinci,,
    """

private func sample(_ folder: URL) throws -> StagedImport {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let source = folder.appending(path: "Modern History.csv")
    try history.write(to: source, atomically: true, encoding: .utf8)
    return try StagedImport(source: source)
}

@Test func previewAndCancelLeaveLibraryUntouched() throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let target = try Library(url: dir.appending(path: "Target.sqlite"))
    let previewURL: URL
    do {
        let draft = try sample(dir)
        previewURL = draft.url
        let deck = try #require(draft.decks.first)
        #expect(draft.count == 8)
        #expect(try draft.preview(deckID: deck.id, query: "hamlet").count == 1)
        #expect(try draft.preview(deckID: deck.id, limit: 1, offset: 2).first?.back == "William Shakespeare")
        #expect(try target.summaries().isEmpty)
        #expect(try !target.hasPendingChanges())
    }
    #expect(!FileManager.default.fileExists(atPath: previewURL.path))
    #expect(try target.summaries().isEmpty)
}

@Test func previewCanImportOnlyOneDeckAndItsMediaAndLinks() throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let target = try Library(url: dir.appending(path: "Target.sqlite"))
    let source = try #require(
        Bundle.module.url(forResource: "modern.apkg", withExtension: nil, subdirectory: "Fixtures"))
    let draft = try StagedImport(source: source)
    var chosen = try #require(draft.decks.first { $0.deck.name == "Test::Signals" }).deck
    #expect(draft.mediaCount == 1)
    let cards = try draft.preview(deckID: chosen.id)
    let energy = try #require(cards.first { $0.front == "Energy" })
    let image = try #require(cards.compactMap(\.backImage).first)
    let state = try Schedule().next(.easy, algorithm: .fsrs)
    try Library(url: draft.url).put(state, kind: "schedule", id: energy.id, parent: chosen.id, date: state.due)
    chosen.isBank = true
    chosen.name = "Physics"
    let saved = try draft.save(
        to: target.url, selected: [chosen], categories: [energy.id: "Units"], keepScheduling: false)
    #expect(saved.count == 3)
    #expect(try target.summaries().map(\.deck.name) == ["Physics"])
    #expect(try target.summaries(banksOnly: true).count == 1)
    #expect(try target.card(energy.id).category == "Units")
    #expect(try target.media(image)?.count == 68)
    #expect(try target.relatedCards(to: energy).map(\.front) == ["Joule"])
    #expect(try target.schedule(energy.id) == nil)
    #expect(try target.hasPendingChanges())
    #expect(throws: LibraryError.self) { try draft.save(to: target.url, selected: [chosen]) }
    #expect(try target.items().count == 3)
}

@Test func suggestionsPreserveExistingCategoriesAndAllowCorrections() async throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let target = try Library(url: dir.appending(path: "Target.sqlite"))
    let draft = try sample(dir)
    let deck = try #require(draft.decks.first).deck
    let cards = try draft.preview(deckID: deck.id)
    let suggestions = try await draft.suggest(in: deck.id, method: .patterns)
    #expect(suggestions.preserved == 1)
    #expect(suggestions.modelCount == 0)
    #expect(
        cards.map { suggestions.values[$0.id] } == [
            "Key Dates", "Vocabulary", "People", "Places", "Formulas", nil, "World History", nil,
        ])
    #expect(try draft.preview(deckID: deck.id)[0].category == nil)
    #expect(try target.summaries().isEmpty)
    var selected = suggestions.values
    selected[cards[2].id] = String(repeating: "x", count: 101)
    #expect(throws: LibraryError.self) { try draft.save(to: target.url, selected: [deck], categories: selected) }
    #expect(try target.summaries().isEmpty)
    #expect(try !target.hasPendingChanges())
    selected[cards[2].id] = "Authors"
    selected[cards[4].id] = ""
    try draft.save(to: target.url, selected: [deck], categories: selected)
    #expect(try target.card(cards[2].id).category == "Authors")
    #expect(try target.card(cards[4].id).category == nil)
    #expect(try target.card(cards[5].id).category == "Keep Me")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CARDSTOCK_TEST_MODEL"] == "1"))
func testOnDeviceModelWhenRequested() async throws {
    if let reason = SuggestionMethod.unavailableReason {
        print("On-device model unavailable. \(reason)")
        return
    }
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let draft = try sample(dir)
    let deck = try #require(draft.decks.first).deck
    let suggestions = try await draft.suggest(in: deck.id, method: .intelligence)
    #expect(suggestions.modelCount > 0)
    #expect(suggestions.fallbackCount == 0)
    let rows = try draft.preview(deckID: deck.id)
    #expect(suggestions.values[rows[0].id] == "Key Dates")
    #expect(suggestions.values[rows[1].id] == "Vocabulary")
    #expect(suggestions.values[rows[5].id] == nil)
    print("On-device labels for the history fixture:", rows.map { suggestions.values[$0.id] ?? "—" })
}

@Test func streamingTextExportPreservesQuotedFieldsAndProtectsExistingFiles() throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = try Library(url: dir.appending(path: "Source.sqlite"))
    let deck = Deck(name: "A chapter")
    try source.save(deck)
    let cards = (0..<750).map { index in
        Flashcard(
            deckID: deck.id, front: "Name \"A\"\t\(index)?",
            back: "A description\nwith a second line and enough text to span multiple writes.", tags: ["chapter"],
            category: "Key Terms")
    }
    try source.saveCards(cards)
    let url = dir.appending(path: "Deck.txt")
    try source.exportText(deckID: deck.id, to: url)
    let encoded = try String(contentsOf: url, encoding: .utf8)
    #expect(encoded.utf8.count > 65_536)
    #expect(encoded == (try source.exportText(deckID: deck.id)))
    #expect(throws: (any Error).self) { try source.exportText(deckID: deck.id, to: url) }
    #expect(try String(contentsOf: url, encoding: .utf8) == encoded)
    let staged = try StagedImport(source: url)
    let imported = try #require(staged.decks.first)
    #expect(staged.count == cards.count)
    let preview = try #require(staged.preview(deckID: imported.id, limit: 1).first)
    #expect(preview.front.contains("\"A\"\t"))
    #expect(preview.back == cards[0].back)
    #expect(preview.category == "Key Terms")
    let bad = dir.appending(path: "missing.txt")
    #expect(throws: LibraryError.self) { try source.exportText(deckID: "missing", to: bad) }
    #expect(!FileManager.default.fileExists(atPath: bad.path))
}
