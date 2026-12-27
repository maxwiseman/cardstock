import CoreGraphics
import Foundation
import Testing

@testable import CardKit

struct AnkiExportTests {
    // An 80×64 image with a red swatch near the top and a green one near
    // the bottom. Asymmetry catches accidentally inverted mask coordinates.
    private let png = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAFAAAABACAIAAAACpWdhAAAAZUlEQVR42u3YsQ0AMAwCMP5/un0iGVCMeMAj5B1LgIGBgYGBG8DJTIGBgYGBgYGBgYGBgYGBm8AeD2BgYGBgYGBgYGBgYOCD4KH5H2BgYGBgYGBgYGBgYGDgJrDHAxgYGBgYeD0fRVHNHNF45dgAAAAASUVORK5CYII="
    )!
    private let wav =
        Data(base64Encoded: "UklGRmQGAABXQVZFZm10IBAAAAABAAEAQB8AAIA+AAACABAAZGF0YUAGAAAA")! + Data(count: 1599)

    @Test func packageRoundTrip() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try Library(url: folder.appending(path: "source.sqlite"))
        let deck = Deck(name: "Physics & Math::Unit 2")
        let privateDeck = Deck(name: "Another deck")
        try source.save(deck)
        try source.save(privateDeck)
        try source.save(Flashcard(deckID: privateDeck.id, front: "Private", back: "Unrelated"))
        let image = try source.addMedia(png, deckID: deck.id)
        let sound = try source.addMedia(wav, deckID: deck.id)
        var sample = Flashcard(
            deckID: deck.id, front: "Compare <a> & b\n$x < y$ [sound:literal.wav]",
            back: #"Yes > no $$\frac{1}{2}$$"#, tags: ["algebra", "quiz"], category: "Key Ideas")
        sample.frontImage = image
        sample.backImage = image
        sample.backAudio = sound
        var formula = Flashcard(deckID: deck.id, front: "Double 3", back: "6")
        formula.formula = FormulaDefinition(
            prompt: "Double {{x}}", expression: "2*x", variables: [.init(name: "x", minimum: 1, maximum: 10)])
        var audio = Flashcard(deckID: deck.id, front: "", back: "Silence")
        audio.frontAudio = sound
        try source.saveCards([sample, formula, audio])
        try source.review(sample.id, grade: .good)
        let mask = try #require(OcclusionMask(x: 0.1, y: 0.125, width: 0.3, height: 0.25))
        try source.createDiagram(
            in: deck.id, image: DiagramImage(data: png), labels: [.init(mask: mask)], prompt: "Which color?")
        let output = folder.appending(path: "test.apkg")
        try source.exportAnki(deck.id, to: output)
        #expect(try source.schedule(sample.id) != nil)
        let preview = try StagedImport(source: output)
        #expect(preview.decks.map(\.deck.name) == [deck.name])
        #expect(preview.count == 4)
        #expect(preview.mediaCount == 4)
        #expect(preview.warnings.isEmpty)
        let imported = try #require(preview.decks.first)
        #expect(imported.reviewed == 0)
        let cards = try preview.preview(deckID: imported.id)
        let copy = try #require(cards.first { $0.front == MathMarkup(sample.front).ankiText })
        #expect(copy.back == MathMarkup(sample.back).ankiText)
        #expect(copy.tags == sample.tags)
        #expect(copy.category == "Key Ideas")
        #expect(copy.frontImage == copy.backImage)
        #expect(copy.frontAudio == nil)
        let file = try #require(copy.frontImage)
        let clip = try #require(copy.backAudio)
        #expect(try preview.media(file) == png)
        #expect(try preview.media(clip) == wav)
        #expect(cards.contains { $0.frontAudio == clip && $0.front.isEmpty && $0.back == "Silence" })
        #expect(cards.contains { $0.front == "Double 3" && $0.back == "6" && $0.formula == nil })
        let diagram = try #require(cards.first { $0.front == "Which color?" })
        #expect(diagram.occlusion == nil && diagram.back.isEmpty)
        let question = try #require(try diagram.frontImage.flatMap { try preview.media($0) })
        let answer = try #require(try diagram.backImage.flatMap { try preview.media($0) })
        let covered = try pixel(question, x: 20, y: 16)
        let revealed = try pixel(answer, x: 20, y: 16)
        let border = try pixel(answer, x: 7, y: 16)
        #expect(covered[2] > covered[0])
        #expect(revealed[0] > 240 && revealed[2] < 15)
        #expect(border[1] > border[0])
        #expect(try pixel(question, x: 20, y: 48) == pixel(png, x: 20, y: 48))

        // The independent Python smoke test supplies a fresh, disposable URL.
        if let destination = ProcessInfo.processInfo.environment["CARDSTOCK_ANKI_SMOKE_OUTPUT"] {
            try FileManager.default.copyItem(at: output, to: URL(fileURLWithPath: destination))
        }
    }

    @Test func textOnlyDeckExportsEveryPageAndLiteralMarkup() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try Library(url: folder.appending(path: "source.sqlite"))
        let deck = Deck(name: "Syntax")
        try source.save(deck)
        let literal = "{{c1::image-occlusion:rect:left=.1:top=.25:width=.2:height=.5}}"
        let cards = (1...251).map { Flashcard(deckID: deck.id, front: "Example \($0)", back: literal) }
        try source.saveCards(cards)
        let output = folder.appending(path: "syntax.apkg")
        try source.exportAnki(deck.id, to: output)
        let preview = try StagedImport(source: output)
        #expect(preview.count == 251 && preview.mediaCount == 0)
        let imported = try #require(preview.decks.first)
        #expect(try preview.preview(deckID: imported.id, offset: 250).first?.back == literal)
    }

    @Test func edgeToEdgeMaskStillHasAVisibleOutline() throws {
        let mask = try #require(OcclusionMask(x: 0, y: 0, width: 1, height: 1))
        let (answer, _) = try AnkiExportMedia.picture(png, mask: mask, revealed: true)
        let edge = try pixel(answer, x: 0, y: 16)
        #expect(edge[1] > edge[0])
        #expect(try pixel(answer, x: 20, y: 16) == pixel(png, x: 20, y: 16))
    }

    @Test func exportFailuresLeaveNoPartialPackage() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try Library(url: folder.appending(path: "source.sqlite"))
        let deck = Deck(name: "Sample")
        try source.save(deck)
        let output = folder.appending(path: "test.apkg")
        #expect(throws: LibraryError.self) { try source.exportAnki(deck.id, to: output) }
        var card = Flashcard(deckID: deck.id, front: "Question", back: "Answer")
        card.frontImage = "missing"
        try source.save(card)
        #expect(throws: LibraryError.self) { try source.exportAnki(deck.id, to: output) }
        card.frontImage = nil
        card.frontAudio = try source.addMedia(Data("unknown format".utf8), deckID: deck.id)
        try source.save(card)
        #expect(throws: LibraryError.self) { try source.exportAnki(deck.id, to: output) }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        card.frontAudio = nil
        try source.save(card)
        let original = Data("Existing file".utf8)
        try original.write(to: output)
        #expect(throws: LibraryError.self) { try source.exportAnki(deck.id, to: output) }
        #expect(try Data(contentsOf: output) == original)
    }

    private func pixel(_ data: Data, x: Int, y: Int) throws -> [UInt8] {
        let image = try DiagramImage(data: data).pixels
        let part = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let context = try #require(
            CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(part, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let raw = try #require(context.data)
        return Array(UnsafeRawBufferPointer(start: raw, count: 4))
    }
}
