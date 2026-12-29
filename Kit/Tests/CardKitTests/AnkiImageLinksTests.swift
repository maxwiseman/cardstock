import Foundation
import Testing

@testable import CardKit

struct AnkiImageLinksTests {
    private let front = "https://images.example.org/a%2Fb.png?sig=a%2Bb&size=2"
    private let back = "https://images.example.org/answer.png"

    private func collection(in dir: URL, mixed: Bool = false) throws -> (URL, Data) {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let source = dir.appending(path: "Images.anki2")
        let fixture = try #require(
            Bundle.module.url(forResource: "legacy.apkg", withExtension: nil, subdirectory: "Fixtures"))
        let archive = try AnkiArchive(url: fixture)
        try archive.database(to: source)
        let db = try Database(url: source)
        if !mixed {
            try db.run("DELETE FROM cards WHERE nid NOT IN (SELECT id FROM notes WHERE flds LIKE 'Energy%')")
        }
        let escaped = front.replacingOccurrences(of: "&", with: "&amp;")
        let fields = "<img src='\(escaped)'>\u{1f}<img src='\(back)'>"
        try db.run("UPDATE notes SET flds=? WHERE flds LIKE 'Energy%'", [.text(fields)])
        return (source, try #require(try archive.media("dot.png")))
    }

    @Test func detectsOnceAndStoresBothSidesOffline() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (source, image) = try collection(in: dir)
        #expect(throws: LibraryError.self) { try StagedImport(source: source) }
        do {
            _ = try StagedImport(source: source, detectLinkedImages: true)
            Issue.record("Expected a download decision")
        } catch let links as AnkiImageLinks {
            #expect(!links.canSkip)
            #expect(links.hosts == ["images.example.org"])
            #expect(Set(links.urls.map(\.absoluteString)) == [front, back])
            let preview = try await links.preview(source: source, progress: { _, _ in }) { _ in image }
            #expect(preview.warnings.isEmpty)
            #expect(preview.count == 2)
            #expect(preview.mediaCount == 2)
            let deck = try #require(preview.decks.first?.deck)
            let cards = try preview.preview(deckID: deck.id)
            let first = try #require(cards.first)
            let second = try #require(cards.last)
            #expect(first.frontImage == second.backImage)
            #expect(first.backImage == second.frontImage)
            let library = try Library(url: dir.appending(path: "Target.sqlite"))
            try preview.save(to: library.url, selected: [deck])
            for id in [first.frontImage, first.backImage] {
                let mediaID = try #require(id)
                #expect(try library.media(mediaID) == image)
            }
        }
    }

    @Test func mixedDeckCanSkipDownloadsAndRejectsInvalidImages() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (source, _) = try collection(in: dir, mixed: true)
        do {
            _ = try StagedImport(source: source, detectLinkedImages: true)
            Issue.record("Expected a download decision")
        } catch let links as AnkiImageLinks {
            #expect(links.canSkip)
            let offline = try StagedImport(source: source)
            #expect(offline.count == 3)
            let partial = try await links.preview(source: source, progress: { _, _ in }) { _ in
                Data("<html>Sign in</html>".utf8)
            }
            #expect(partial.count == offline.count)
            #expect(partial.mediaCount == 0)
            #expect(partial.warnings.contains { $0.contains("Couldn’t download 2") })
        }
    }

    @Test func rejectsUnsafeImageSources() {
        for value in [
            "file:///etc/hosts", "http://images.example.org/a", "https://user:password@example.org/image",
            "https://localhost/test", "https://127.0.0.1/x", "https://[::1]/x", "https://device.local/x",
            "https://example.org:8080/x",
        ] {
            #expect(AnkiImageLinks.url(value) == nil)
        }
        #expect(AnkiSide("<img src='a%20b.png'>").image == "a b.png")
    }
}
