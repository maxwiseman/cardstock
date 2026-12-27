import Foundation
import Testing

@testable import CardKit

struct ImageOcclusionTests {
    private func fixture(_ test: (Library, Deck, DiagramImage, [DiagramLabel]) throws -> Void) throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try Library(url: folder.appending(path: "diagram.sqlite"))
        let deck = Deck(name: "Geometry")
        try library.save(deck)
        let data = try #require(
            Data(
                base64Encoded:
                    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let image = try DiagramImage(data: data)
        let labels = try ["Base", "Height", "Hypotenuse"].enumerated().map { index, word in
            let mask = try #require(OcclusionMask(x: 0.2, y: Double(index) * 0.25, width: 0.2, height: 0.1))
            return DiagramLabel(mask: mask, answer: word)
        }
        try test(library, deck, image, labels)
    }

    @Test func drawingAndMovingStayInBounds() throws {
        let size = CGSize(width: 400, height: 200)
        let drag = try #require(OcclusionMask(from: CGPoint(x: 300, y: 150), to: CGPoint(x: 100, y: 50), in: size))
        #expect(drag.rect(in: CGSize(width: 200, height: 100)) == CGRect(x: 50, y: 25, width: 100, height: 50))
        let moved = drag.moved(by: CGSize(width: -900, height: 900), in: size)
        #expect(moved.rect(in: size) == CGRect(x: 0, y: 100, width: 200, height: 100))
        #expect(moved.moved(by: CGSize(width: 20, height: 20), in: .zero) == moved)
        let larger = drag.resized(by: CGSize(width: 300, height: 300), in: size)
        #expect(larger.rect(in: size) == CGRect(x: 100, y: 50, width: 300, height: 150))
        let smaller = drag.resized(by: CGSize(width: -300, height: -300), in: size)
        #expect(abs(smaller.rect(in: size).width - 6) < 0.001)
        #expect(abs(smaller.rect(in: size).height - 6) < 0.001)
        let edge = try #require(OcclusionMask(from: CGPoint(x: 200, y: 100), to: CGPoint(x: 800, y: -80), in: size))
        #expect(edge.rect(in: size) == CGRect(x: 200, y: 0, width: 200, height: 100))
        #expect(OcclusionMask(from: .zero, to: .zero, in: size) == nil)
        #expect(OcclusionMask(x: 0, y: 0, width: 1.25, height: 0.5) == nil)
        #expect(OcclusionMask(x: 0, y: -0.5, width: 1, height: 0.2) == nil)
        #expect(OcclusionMask(x: 0, y: 0, width: .nan, height: 1) == nil)
        let invalid = Data(#"{"x":0,"y":0,"width":1.2,"height":1}"#.utf8)
        #expect(throws: LibraryError.self) { try JSONDecoder().decode(OcclusionMask.self, from: invalid) }
        #expect(throws: LibraryError.self) { try DiagramImage(data: Data("Not an image".utf8)) }
    }

    @Test func oneImageAndIndependentSiblings() throws {
        try fixture { db, deck, image, labels in
            let cards = try db.createDiagram(
                in: deck.id, image: image, labels: labels, prompt: " What is hidden? ", category: " Triangles ")
            let second = try Library(url: db.url)
            #expect(try second.items().count == 3)
            #expect(try second.pending().filter { $0.kind == "link" }.count == 3)
            let media = try #require(cards.first?.frontImage)
            #expect(try second.media(media) == image.data)
            #expect(cards.allSatisfy { $0.frontImage == media && $0.backImage == media })
            #expect(cards.allSatisfy { $0.category == "Triangles" && $0.front == "What is hidden?" })
            #expect(cards.map(\.back) == labels.map(\.answer))
            let choices = try second.choices(for: cards[0])
            #expect(Set(choices) == Set(labels.map(\.answer)))
            for (card, label) in zip(cards, labels) {
                #expect(try second.card(card.id).occlusion == label.mask)
                #expect(try second.relatedCards(to: card).count == 2)
            }
            var original = cards[0]
            original.starred = true
            original.tags = ["quiz"]
            try second.save(original)
            var label = labels[0]
            label.mask = label.mask.moved(by: CGSize(width: 10, height: 0), in: CGSize(width: 100, height: 100))
            label.answer = " The base "
            let saved = try db.updateDiagram(original, label: label, prompt: "Name the side.", category: "Sides")
            #expect(saved.id == original.id)
            #expect(saved.back == "The base")
            #expect(saved.starred && saved.tags == ["quiz"])
            #expect(try second.card(saved.id).occlusion == label.mask)
            #expect(try second.card(cards[1].id) == cards[1])
            #expect(try second.relatedCards(to: saved).count == 2)
            #expect(throws: LibraryError.self) {
                try second.updateDiagram(original, label: label, prompt: "Stale edit", category: nil)
            }
            try db.deleteCard(saved.id)
            #expect(try second.media(media) == image.data)
            #expect(try second.relatedCards(to: cards[1]).count == 1)
            try db.deleteDeck(deck.id)
            #expect(try second.media(media) == nil)
        }
    }

    @Test func drawingMasksDoesNotRequireTranscribingLabels() throws {
        try fixture { db, deck, image, labels in
            let masks = labels.map { DiagramLabel(mask: $0.mask) }
            let cards = try db.createDiagram(in: deck.id, image: image, labels: masks)
            #expect(cards.count == 3)
            #expect(cards.allSatisfy { $0.back.isEmpty && $0.backImage == $0.frontImage && $0.backImage != nil })
            #expect(try db.choices(for: cards[0]).isEmpty)
            let revised = try db.updateDiagram(cards[0], label: masks[0], prompt: "Show the region.", category: "Parts")
            #expect(revised.back.isEmpty && revised.category == "Parts")
            let labeled = try db.updateDiagram(cards[1], label: labels[1], prompt: "Which side?", category: nil)
            #expect(labeled.back == "Height")
            #expect(try db.card(cards[0].id).back.isEmpty)
        }
    }

    @Test func failedBatchRollsBackImageCardsAndLinks() throws {
        try fixture { db, deck, image, labels in
            var invalid = labels
            invalid[2].answer = String(repeating: "x", count: 800_000)
            #expect(throws: LibraryError.self) { try db.createDiagram(in: deck.id, image: image, labels: invalid) }
            #expect(throws: LibraryError.self) { try db.createDiagram(in: deck.id, image: image, labels: []) }
            #expect(throws: LibraryError.self) {
                try db.createDiagram(in: deck.id, image: image, labels: [labels[0], labels[0]])
            }
            #expect(throws: LibraryError.self) { try db.createDiagram(in: "missing", image: image, labels: labels) }
            let rows = try db.items()
            let changes = try db.pending()
            #expect(rows.isEmpty)
            #expect(changes.map(\.kind) == ["deck"])
        }
    }
}
