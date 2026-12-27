import Foundation
import Testing

@testable import CardKit

struct CardSearchTests {
    private func temporary(_ body: (Library, Deck) throws -> Void) throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try Library(url: folder.appending(path: "Search.sqlite"))
        let deck = Deck(name: "Languages")
        try db.save(deck)
        try body(db, deck)
    }

    @Test func matchesUnicodeAndLiteralFields() throws {
        try temporary { db, deck in
            let french = Flashcard(
                deckID: deck.id, front: "ÉCOLE", back: "A school", tags: ["La \"Fête\"", "Été"], category: "Géographie")
            let cities = Flashcard(
                deckID: deck.id, front: "МОСКВА", back: "東京", tags: ["Αθήνα", "Straße"], category: "Ｆｉｎａｌ")
            let literal = Flashcard(
                deckID: deck.id, front: "Look [here]", back: "100%_done", tags: [#"a\b"#])
            let plain = Flashcard(deckID: deck.id, front: "New", back: "York")
            try db.saveCards([french, cities, literal, plain])
            for query in ["ecole", "école", "E\u{301}cole", "  geographie  ", #"la "fete""#, "ete", "SCHOOL"] {
                #expect(try db.items(search: query).map(\.id) == [french.id], "\(query)")
            }
            for query in ["москва", "東京", "ΑΘΗΝΑ", "final", "STRASSE"] {
                #expect(try db.items(search: query).map(\.id) == [cities.id], "\(query)")
            }
            for query in ["[", "]", "%", "_", #"a\b"#] {
                #expect(try db.items(search: query).map(\.id) == [literal.id], "\(query)")
            }
            #expect(try db.items(search: "\"").map(\.id) == [french.id])
            #expect(try db.items(search: "New York").isEmpty)
            #expect(try db.items(search: "NewYork").isEmpty)
            #expect(try db.items(search: "  ").count == 4)
        }
    }

    @Test func matchesBeforePaginationAndRespectsScope() throws {
        try temporary { db, deck in
            let other = Deck(name: "Elsewhere")
            try db.save(other)
            let cards = (0..<310).map { i in
                Flashcard(
                    id: String(format: "card-%03d", i), deckID: deck.id, front: "Term \(i)", back: "Answer",
                    tags: i.isMultiple(of: 3) ? ["FranÇais"] : [], starred: i.isMultiple(of: 2),
                    created: Date(timeIntervalSince1970: 100))
            }
            try db.saveCards(cards + [Flashcard(deckID: other.id, front: "Francais", back: "Other")])
            let expected = cards.filter { !$0.tags.isEmpty }.map(\.id)
            let pages = try [0, 50, 100].flatMap {
                try db.items(deckID: deck.id, search: "francais", limit: 50, offset: $0).map(\.id)
            }
            #expect(pages == expected)
            let starred = try db.items(deckID: deck.id, filter: .starred, search: "FRANÇAIS")
            #expect(starred.map(\.id) == cards.filter { !$0.tags.isEmpty && $0.starred }.map(\.id))
            #expect(try db.items(search: "francais", limit: 200).count == expected.count + 1)
            var updated = cards[0]
            updated.tags = ["Italiano"]
            try db.save(updated)
            try db.deleteCard(cards[3].id)
            #expect(try db.items(deckID: deck.id, search: "francais", limit: 1).first?.id == cards[6].id)
        }
    }

    @Test func knowledgeMapOnlyMatchesPromptAndCategory() throws {
        try temporary { db, deck in
            let a = Flashcard(deckID: deck.id, front: "École", back: "School", tags: ["campus"])
            let b = Flashcard(deckID: deck.id, front: "University", back: "École", category: "Études")
            try db.saveCards([a, b])
            try db.commit(a, related: [b.id])
            #expect(try db.linkedPrompts(in: deck.id, matching: "ecole").map(\.id) == [a.id])
            #expect(try db.linkedPrompts(in: deck.id, matching: "etudes").map(\.id) == [b.id])
            #expect(try db.linkedPrompts(in: deck.id, matching: "campus").isEmpty)
            #expect(try db.linkedPrompts(in: deck.id, matching: "school").isEmpty)
        }
    }

    @Test func cancelledScanStopsAndReleasesTheConnection() async throws {
        try await Task {
            try temporary { db, _ in
                let scan = """
                    WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<10000)
                    SELECT i FROM n
                    """
                var visited = 0
                #expect(throws: CancellationError.self) {
                    try db.db.query(scan, cancellable: true) { row in
                        visited += 1
                        if visited == 1 { withUnsafeCurrentTask { $0?.cancel() } }
                        return row.int(0)
                    }
                }
                #expect(visited > 0 && visited < 10_000)
                #expect(throws: CancellationError.self) { try db.items(search: "cancelled") }
                // A normal query after cancellation must not inherit the progress handler.
                let normal = try db.db.query(scan) { $0.int(0) }
                #expect(normal.count == 10_000)
            }
        }.value
    }
}
