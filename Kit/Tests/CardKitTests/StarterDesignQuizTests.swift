import Foundation
import Testing

@testable import CardKit

struct StarterDesignQuizTests {
    private let design = "example-1"

    private func withSamples(_ body: (Library) throws -> Void) throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try Library(url: folder.appending(path: "Examples.sqlite"))
        try db.installExamplesIfEmpty()
        try body(db)
    }

    private func originalCards(_ db: Library) throws -> [Flashcard] {
        try db.items(deckID: design).map { item in
            var card = item.card
            card.distractors = nil
            card.distractorExplanations = nil
            card.answerExplanation = nil
            try db.store(card, stamp: card.created.addingTimeInterval(1))
            return card
        }
    }

    private func acknowledgeAll(_ db: Library) throws {
        for item in try db.pending() { try db.acknowledge(item) }
    }

    @Test func onlyDesignReceivesExplanationsAndThreeChoices() throws {
        try withSamples { db in
            let cards = try db.items(limit: 200).map(\.card)
            let enriched = cards.filter { $0.deckID == design }
            #expect(enriched.count == 7)
            #expect(
                enriched.map(\.category) == [
                    "Composition", "Typography", "Typography", "Composition", "Color", "Typography", "Composition",
                ])
            for card in enriched {
                let options = try db.choices(for: card)
                #expect(Set(options).count == 4)
                #expect(card.distractors?.count == 3 && card.distractorExplanations?.count == 3)
                #expect(Set(options.compactMap { card.explanation(forAnswer: $0) }).count == 4)
            }
            #expect(
                cards.filter { $0.deckID != design }.allSatisfy {
                    $0.answerExplanation == nil && $0.distractors == nil && $0.distractorExplanations == nil
                })
            for row in try db.pending() where row.kind == "card" {
                #expect(row.stamp == row.sort + (row.parent == design ? 2 : 1))
            }
            try acknowledgeAll(db)
            try db.installExamplesIfEmpty()
            #expect(try !db.hasPendingChanges())
        }
    }

    @Test func originalUpgradeMatchesFreshInstallAndPreservesStudyData() throws {
        try withSamples { db in
            let fresh = try db.items(deckID: design).map(\.card)
            let old = try originalCards(db)
            let id = old[0].id
            let schedule = try db.review(id, grade: .good)
            try db.recordAnswer(old[0], correct: false)
            try db.saveNote("Look at the gap.", for: id)
            try db.setLink(from: old[0], to: old[1].id, active: true)
            let history = try db.history(of: id).map(\.id)
            try acknowledgeAll(db)
            try db.installExamplesIfEmpty()
            #expect(try db.items(deckID: design).map(\.card) == fresh)
            #expect(try db.schedule(id)?.due == schedule.due)
            #expect(try db.history(of: id).map(\.id) == history)
            #expect(try db.note(for: id)?.body == "Look at the gap.")
            #expect(try db.relatedCards(to: old[0]).map(\.id) == [old[1].id])
            let changes = try db.pending()
            #expect(Set(changes.map(\.id)) == Set(old.map(\.id)))
            #expect(changes.allSatisfy { $0.kind == "card" && $0.stamp == $0.sort + 2 })
            try acknowledgeAll(db)
            try db.installExamplesIfEmpty()
            #expect(try !db.hasPendingChanges())
        }
    }

    @Test func skipsEditsUnknownFieldsAndDeletedCards() throws {
        try withSamples { db in
            let old = try originalCards(db)
            var edited = old[0]
            edited.distractors = ["My own answer"]
            try db.save(edited)
            try db.save(old[1])  // A user save with the exact original words still wins.
            var tagged = old[2]
            tagged.tags = ["private"]
            try db.store(tagged, stamp: tagged.created.addingTimeInterval(1))
            let record = try #require(db.pending().first { $0.id == old[3].id })
            let bytes = try #require(record.payload)
            var fields = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            fields["futureField"] = "Preserve"
            let future = try JSONSerialization.data(withJSONObject: fields)
            try db.write(
                Change(
                    kind: "card", id: record.id, parent: record.parent, stamp: record.stamp,
                    sort: record.sort, flag: false, payload: future))
            try db.deleteCard(old[4].id)
            try acknowledgeAll(db)
            try db.installExamplesIfEmpty()
            #expect(try db.card(edited.id) == edited)
            #expect(try db.card(old[1].id) == old[1])
            #expect(try db.card(tagged.id) == tagged)
            let retained = try db.db.query("SELECT payload FROM objects WHERE kind='card' AND id=?", [.text(record.id)])
            {
                $0.data(0)
            }
            #expect(retained == [future])
            #expect(throws: LibraryError.self) { try db.card(old[4].id) }
            #expect(try Set(db.pending().map(\.id)) == Set(old.suffix(2).map(\.id)))
        }
    }

    @Test func skipsRenamedRetimestampedAndRemovedDecks() throws {
        try withSamples { db in
            let old = try originalCards(db)
            let deck = try db.deck(design)
            var renamed = deck
            renamed.name = "Personal design notes"
            try db.put(renamed, kind: "deck", id: design, date: deck.created, stamp: deck.created)
            try acknowledgeAll(db)
            try db.installExamplesIfEmpty()
            #expect(try !db.hasPendingChanges())
            try db.save(deck)
            try acknowledgeAll(db)
            try db.installExamplesIfEmpty()
            #expect(try db.items(deckID: design).map(\.card) == old)
            #expect(try !db.hasPendingChanges())
            try db.deleteDeck(design)
            try acknowledgeAll(db)
            try db.installExamplesIfEmpty()
            #expect(throws: LibraryError.self) { try db.deck(design) }
            #expect(try !db.hasPendingChanges())
        }
    }

    @Test func clearingLocallyOrBySyncSurvivesOldAndEnrichedSamples() throws {
        try withSamples { local in
            try withSamples { remote in
                let enriched = try #require(local.pending().first { $0.id == "example-1-0" })
                let original = try originalCards(remote)[0]
                let old = try #require(remote.pending().first { $0.id == original.id })
                try remote.installExamplesIfEmpty()
                try remote.save(original)
                let cleared = try #require(remote.pending().first { $0.id == original.id })
                try local.merge(cleared)
                for library in [local, remote] {
                    try library.merge(enriched)
                    try library.merge(old)
                    try acknowledgeAll(library)
                    try library.installExamplesIfEmpty()
                    #expect(try library.card(original.id) == original)
                    #expect(try !library.hasPendingChanges())
                }
            }
        }
    }
}
