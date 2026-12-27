import Foundation
import Testing

@testable import CardKit

struct AnkiImageOcclusionTests {
    private func fixture(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: "apkg", subdirectory: "Fixtures"))
    }

    @Test(arguments: ["diagram-legacy", "diagram-modern"])
    func ankiDiagramsSurvivePreviewAndImport(_ name: String) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try Library(url: folder.appending(path: "target.sqlite"))
        let preview = try StagedImport(source: fixture(name))
        #expect(preview.decks.map(\.deck.name) == ["Palette"])
        #expect(preview.count == 4)
        #expect(preview.mediaCount == 1)
        #expect(preview.warnings.contains { $0.contains("Skipped 6 image occlusion cards") })
        #expect(preview.warnings.contains { $0.contains("Skipped 2 diagram cards") })
        #expect(preview.warnings.contains { $0.contains("Back Extra") })
        #expect(preview.warnings.contains { $0.contains("text labels") })
        let deck = try #require(preview.decks.first?.deck)
        let cards = try preview.preview(deckID: deck.id)
        let basic = try #require(cards.first { $0.front == "Color of a lemon" })
        #expect(basic.back == "Yellow")
        let diagrams = cards.filter { $0.occlusion != nil }
        #expect(diagrams.count == 3)
        let image = try #require(diagrams.first?.frontImage)
        #expect(diagrams.allSatisfy { $0.frontImage == image && $0.backImage == image && $0.back.isEmpty })
        #expect(diagrams.allSatisfy { $0.tags == ["paint"] && $0.category == "Colors" })
        let mixed = diagrams.filter { $0.front == "Which color is hidden?" }
        let left = try #require(mixed.first { $0.occlusion?.x == 0.1 })
        let right = try #require(mixed.first { $0.occlusion?.x == 0.7 })
        let center = try #require(diagrams.first { $0.front == "Name the hidden label." })
        #expect(center.occlusion == OcclusionMask(x: 0.4, y: 0.25, width: 0.2, height: 0.5))
        try preview.save(to: library.url, selected: [deck])
        #expect(try library.relatedCards(to: left).map(\.id) == [right.id])
        #expect(try library.relatedCards(to: center).isEmpty)
        let data = try #require(try library.media(image))
        #expect(try preview.media(image) == data)
        let pixels = try DiagramImage(data: data).pixels
        #expect(pixels.width == 240 && pixels.height == 100)
        #expect(try library.card(right.id) == right)

        // The original answers are pixels. Text grading and distractor
        // selection should only become available after adding a label.
        #expect(QuizChoices.similarity(basic, left) == nil)
        #expect(try library.choices(for: left).isEmpty)
        #expect(throws: LibraryError.self) {
            try StudySession(
                library: library, mode: .quiz, deckID: deck.id, ids: [basic.id, left.id], comparePair: true)
        }
        #expect(throws: LibraryError.self) {
            try StudySession(library: library, mode: .quiz, deckID: deck.id, ids: [left.id])
        }
        for mode in [StudyMode.review, .write] {
            let session = try StudySession(library: library, mode: mode, deckID: deck.id, ids: [left.id])
            #expect(session.current?.card.occlusion == left.occlusion)
            #expect(session.current?.card.backImage == image)
            #expect(session.choices.isEmpty)
            if mode == .write {
                await session.check("Red", allowModel: false)
                #expect(session.assessment?.outcome == .selfCheck)
            } else {
                session.reveal()
            }
            #expect(session.revealed)
            try session.advance(grade: .good)
            #expect(session.finished)
        }
        let label = try #require(left.occlusion)
        var edited = try library.updateDiagram(
            left, label: DiagramLabel(mask: label, answer: "Red"), prompt: left.front, category: left.category)
        #expect(QuizChoices.canUse(edited))
        edited.distractors = ["Blue", "Green", "Purple"]
        try library.save(edited)
        let quiz = try StudySession(library: library, mode: .quiz, deckID: deck.id, ids: [left.id, right.id])
        #expect(quiz.items.map(\.id) == [left.id])
        #expect(quiz.current?.card.occlusion == label)
        #expect(Set(quiz.choices) == ["Red", "Blue", "Green", "Purple"])
        try quiz.answer("Red")
        try quiz.advance()
        #expect(quiz.finished && quiz.correct == 1)
        #expect(try library.card(right.id).back.isEmpty)
    }

    @Test func allUnsupportedIsActionableAndAtomic() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try Library(url: folder.appending(path: "target.sqlite"))
        let raw = folder.appending(path: "missing-media.anki2")
        try AnkiArchive(url: fixture("diagram-legacy")).database(to: raw)
        // A standalone collection has no archive media. Remove just the
        // ordinary card to exercise the all-skipped error path.
        try Database(url: raw).run("DELETE FROM cards WHERE nid IN (SELECT id FROM notes WHERE flds LIKE 'Color%')")
        do {
            _ = try library.importFile(raw)
            Issue.record("An empty import should throw.")
        } catch let error as LibraryError {
            #expect(error.message.contains("Hide One"))
            #expect(error.message.contains("media included"))
        }
        #expect(try library.summaries().isEmpty)
        #expect(try !library.hasPendingChanges())
    }

    @Test func textExportsDetectAnkiCanvasAndPreserveOrdinaryWords() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try Library(url: folder.appending(path: "target.sqlite"))
        let gap = String(repeating: " ", count: 20)
        let text = """
            #separator:tab
            #html:false
            Which color?\tWhich color?\(gap)Toggle Masks  Primary colors
            \tToggle Masks
            What is the button called?\tToggle Masks
            Name a command.\tName a command. Toggle Masks
            Toggle Masks\tShow or hide all covered areas.
            """
        let plain = try library.importText(text, name: "Cards")
        #expect(plain.count == 3)
        #expect(plain.warnings.count == 1)
        #expect(plain.warnings.first?.contains("Skipped 2 image occlusion rows") == true)
        let html = """
            #separator:tab
            #html:true
            "<div>Which color?</div><canvas id=""image-occlusion-canvas""></canvas>
            <script>anki.imageOcclusion.setup()</script>"\tWhich color? <button>Toggle Masks</button>
            Which button?\t<button>Toggle Masks</button>
            """
        let rendered = try library.importText(html, name: "HTML")
        #expect(rendered.count == 1)
        #expect(rendered.warnings.first?.contains(".apkg") == true)
        let note = """
            #separator:tab
            #html:true
            #notetype column:1
            Image Occlusion\t{{c1::image-occlusion:rect:left=.1:top=.25:width=.2:height=.5}}<br>\t<img src='a.png'>\tColor?
            """
        do {
            _ = try library.importText(note, name: "Notes")
            Issue.record("Text-only diagrams need a package with media.")
        } catch let error as LibraryError {
            #expect(error.message.contains(".apkg"))
        }
        // Without Anki export directives this is an ordinary TSV row.
        let ordinary = try library.importText("Label\tLabel\(gap)Toggle Masks", name: "Commands")
        #expect(ordinary.count == 1 && ordinary.warnings.isEmpty)
    }

    @Test func textExportIncludesEveryPromptAndWarnsAboutEmptyAnswersOnReimport() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try Library(url: folder.appending(path: "target.sqlite"))
        let original = try library.importFile(fixture("diagram-modern"))
        let deck = try #require(original.decks.first)
        let text = try library.exportText(deckID: deck.id)
        #expect(text.split(separator: "\n").filter { !$0.hasPrefix("#") }.count == original.count)
        #expect(text.contains("\"Name the hidden label.\"\t\"\"\t"))
        let reimport = try library.importText(text, name: "Text")
        #expect(reimport.count == 1)
        #expect(reimport.warnings == ["Skipped 3 incomplete rows."])
    }

    @Test func taggedFieldsAndMalformedMasks() throws {
        var layout = AnkiImageOcclusion.Layout()
        layout.add(tag: 0, index: 2)
        layout.add(tag: 1, index: 0)
        layout.add(tag: 2, index: 1)
        let shape = "{{c5::image-occlusion:rect:width=.3:height=.25:top=.0000:left=.7}}<br>"
        func parse(_ raw: String, picture: String = "<img src='a.png'>") -> AnkiImageOcclusion? {
            AnkiImageOcclusion([picture, "Test", raw], layout: layout)
        }
        let diagram = try #require(parse(shape))
        #expect(diagram.prompt == "Test")
        #expect(diagram.masks[4] == OcclusionMask(x: 0.7, y: 0, width: 0.3, height: 0.25))
        // The stock editor can serialize a full width with a trailing decimal point.
        let edge = "{{c1::image-occlusion:rect:left=.0000:top=.0000:width=1.:height=.2}}<br>"
        #expect(parse(edge)?.masks[0] == OcclusionMask(x: 0, y: 0, width: 1, height: 0.2))
        #expect(parse(shape, picture: "<img src='a.png'><img src='b.png'>") == nil)
        for prompt in ["[sound:question.mp3]", "<img src='b.png'>", "<audio src='question.mp3'></audio>"] {
            #expect(AnkiImageOcclusion(["<img src='a.png'>", prompt, shape], layout: layout) == nil)
        }
        for malformed in ["width=.4", "width=-.3", "width=0", "width=NaN", "width=.3:width=.2", "depth=.3"] {
            #expect(parse(shape.replacing("width=.3", with: malformed)) == nil)
        }
        #expect(parse(shape + shape + shape) == nil)
        #expect(parse(shape + "broken data") == nil)
        #expect(parse(shape.replacing("c5", with: "c70000")) == nil)
        guard case .unsupportedDiagram = AnkiNote(shape, layout: nil) else {
            Issue.record("Shape data without trustworthy field tags must never render as text.")
            return
        }
        guard case .ordinary = AnkiNote("What does ::image-occlusion: mean?", layout: nil) else {
            Issue.record("A literal mention of the marker does not encode a mask.")
            return
        }
        layout.add(tag: 1, index: 2)
        #expect(parse(shape) == nil)
    }

    @Test func protobufScalarFieldsRespectWireBounds() throws {
        let valid = Data([0x08, 0x80, 0x01, 0x48, 6, 0x52, 2, 0x41, 0x42])
        #expect(try Protobuf.integer(1, in: valid) == 128)
        #expect(try Protobuf.integer(9, in: valid) == 6)
        #expect(try Protobuf.fields(valid)[10]?.first == Data("AB".utf8))
        for invalid in [
            Data([0x08, 0x80]), Data([0x48] + Array(repeating: 0x80, count: 9) + [2]), Data([0x52, 2, 1]),
        ] {
            #expect(throws: LibraryError.self) { try Protobuf.integer(9, in: invalid) }
        }
    }
}
