import Foundation
import Testing

@testable import CardKit

struct KnowledgeMapTests {
    private func withDeck(_ body: (Library, Deck) throws -> Void) throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try Library(url: url.appending(path: "Map.sqlite"))
        let deck = Deck(name: "Connections")
        try db.save(deck)
        try body(db, deck)
    }

    @Test func traversesCyclesInBothDirectionsAndReflectsGrades() throws {
        try withDeck { db, deck in
            let cards = ["A", "B", "C", "D", "E", "F"].map {
                Flashcard(id: $0, deckID: deck.id, front: "Topic \($0)", back: "Answer \($0)")
            }
            try db.saveCards(cards)
            #expect(try db.knowledgeMap(in: deck.id) == nil)
            try db.commit(cards[0], related: ["B", "C"])
            try db.commit(cards[1], related: ["A", "C", "D"])
            try db.commit(cards[4], related: ["F"])

            let now = Date()
            let schedule = try db.review("A", grade: .easy, at: now.addingTimeInterval(-86400))
            let map = try #require(try db.knowledgeMap(in: deck.id, centeredOn: "D", at: now))
            #expect(map.focus.id == "D")
            #expect(Set(map.studyIDs) == ["A", "B", "C", "D"])
            #expect(map.neighbors(of: "B").map(\.id) == ["A", "C", "D"])
            #expect(map.neighbors(of: "A").map(\.id) == ["B", "C"])
            #expect(map.focus.recall == nil)
            #expect(
                map.nodes.first(where: { $0.id == "A" })?.recall == schedule.predictedRecall(algorithm: .fsrs, at: now))
            #expect(!map.isPartial)

            var changed = deck
            changed.algorithm = .halfLife
            try db.save(changed)
            let switched = try #require(try db.knowledgeMap(in: deck.id, centeredOn: "A", at: now))
            #expect(switched.focus.recall == schedule.predictedRecall(algorithm: .halfLife, at: now))
            try db.commit(cards[4], related: [])
            #expect(try db.knowledgeMap(in: deck.id, centeredOn: "F") == nil)
            #expect(try db.knowledgeMap(in: deck.id)?.focus.id == "B")
            #expect(try db.linkedPrompts(in: deck.id, matching: "topic b").map(\.id) == ["B"])
            #expect(try db.linkedPrompts(in: deck.id, matching: "Answer").isEmpty)
        }
    }

    @Test func staleLinksCannotConnectDeletedCardsOrOtherDecks() throws {
        try withDeck { db, deck in
            let other = Deck(name: "Second deck")
            try db.save(other)
            let a = Flashcard(deckID: deck.id, front: "Front", back: "Back")
            let b = Flashcard(deckID: deck.id, front: "Another", back: "Answer")
            let c = Flashcard(deckID: other.id, front: "Outside", back: "Answer")
            try db.saveCards([a, b, c])
            try db.commit(a, related: [b.id])
            #expect(try db.knowledgeMap(in: deck.id)?.nodes.count == 2)
            // Simulate out-of-order CloudKit changes arriving before their unlink.
            try db.tombstone("card", id: b.id)
            try db.setLink(from: a, to: c.id, active: true)
            #expect(try db.knowledgeMap(in: deck.id) == nil)
            #expect(try db.knowledgeMap(in: deck.id, centeredOn: c.id) == nil)
            #expect(try db.knowledgeMap(in: deck.id, centeredOn: a.id) == nil)
            #expect(try db.linkedPrompts(in: deck.id).isEmpty)
        }
    }

    @Test func masteryReflectsTenLatestUnassistedResultsAndIgnoresFutureEvents() throws {
        try withDeck { db, deck in
            let a = Flashcard(deckID: deck.id, front: "A", back: "B")
            let b = Flashcard(deckID: deck.id, front: "C", back: "D")
            try db.saveCards([a, b])
            try db.commit(a, related: [b.id])
            let time = Date()
            for n in 0..<12 {
                try db.recordAnswer(
                    a, correct: n >= 3, written: n.isMultiple(of: 2),
                    at: time.addingTimeInterval(Double(n - 11)), context: AttemptContext(hints: n == 10 ? 1 : 0))
            }
            try db.recordAnswer(a, correct: false, at: time.addingTimeInterval(10))
            let result = try #require(try db.knowledgeMap(in: deck.id, centeredOn: a.id, at: time))
            #expect(result.focus.mastery == 0.8)
            #expect(result.focus.recall == nil)
            #expect(result.neighbors(of: a.id).first?.mastery == nil)
        }
    }

    @Test func largeComponentHasBoundedStudyAndSearchWindows() throws {
        try withDeck { db, deck in
            let cards = (0..<140).map { i in
                Flashcard(
                    id: "c\(i)", deckID: deck.id, front: "Card \(i)", back: "Answer",
                    category: i % 2 == 0 ? "Dates" : "Places")
            }
            try db.saveCards(cards)
            for i in 1..<cards.count { try db.setLink(from: cards[i], to: cards[i - 1].id, active: true) }
            let cluster = try #require(try db.knowledgeMap(in: deck.id, centeredOn: "c139"))
            #expect(cluster.isPartial)
            #expect(cluster.focus.id == "c139")
            #expect(cluster.studyIDs.count == 50)
            #expect(Set(cluster.studyIDs) == Set(cards.suffix(50).map(\.id)))
            #expect(cluster.links.values.allSatisfy { $0.isSubset(of: cluster.studyIDs) })
            #expect(try db.linkedPrompts(in: deck.id, limit: Int.max).count == 51)
            let first = try db.linkedPrompts(in: deck.id, matching: "dates", limit: 30)
            let next = try db.linkedPrompts(in: deck.id, matching: "dates", limit: 30, offset: 30)
            #expect(first.count == 30 && next.count == 30)
            #expect(Set(first.map(\.id)).isDisjoint(with: next.map(\.id)))
        }
    }
}
