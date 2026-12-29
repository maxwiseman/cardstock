import Foundation

/// A preview lives outside the live library. No source file or
/// security-scoped URL is needed after this initializer returns.
public final class StagedImport: Sendable {
    public let filename: String
    public let decks: [DeckSummary]
    public let warnings: [String]
    public let mediaCount: Int
    public let count: Int
    let url: URL

    public convenience init(source: URL, detectLinkedImages: Bool = false) throws {
        try self.init(source: source, images: detectLinkedImages ? .detect : .offline)
    }

    init(source: URL, images: AnkiImagePolicy) throws {
        filename = source.lastPathComponent
        let folder = URL.temporaryDirectory.appending(path: "CardstockImport-" + UUID().uuidString)
        url = folder.appending(path: "Preview.sqlite")
        do {
            let staging = try Library(url: url)
            let parsed = try staging.importFile(source, images: images)
            count = parsed.count
            warnings = parsed.warnings
            decks = try staging.summaries().sorted {
                $0.deck.name.localizedStandardCompare($1.deck.name) == .orderedAscending
            }
            mediaCount =
                try staging.db.query("SELECT count(*) FROM objects WHERE kind='media'") { $0.int(0) }.first ?? 0
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    public func preview(deckID: String, query: String = "", limit: Int = 50, offset: Int = 0) throws -> [Flashcard] {
        try Library(url: url).items(deckID: deckID, search: query, limit: limit, offset: offset).map(\.card)
    }

    public func media(_ id: String) throws -> Data? {
        try Library(url: url).media(id)
    }

    /// Apply edits in one transaction. Keep the package's generated card IDs so
    /// links, media and schedules survive changes to deck names or categories.
    @discardableResult
    public func save(
        to destination: URL, selected: [Deck], categories: [String: String] = [:],
        keepScheduling: Bool = true
    ) throws -> ImportResult {
        guard !selected.isEmpty else { throw LibraryError("Choose at least one deck to import.") }
        let available = Set(decks.map(\.id))
        let ids = Set(selected.map(\.id))
        guard ids.count == selected.count, ids.isSubset(of: available) else {
            throw LibraryError("Choose each deck from the preview only once.")
        }
        let source = try Database(url: url, readOnly: true)
        let library = try Library(url: destination)
        var imported = 0
        return try library.db.transaction {
            for deck in selected {
                try Task.checkCancellation()
                let carriedOver = try library.db.query(
                    "SELECT 1 FROM objects WHERE kind='deck' AND id=?", [.text(deck.id)]
                ) { $0.int(0) }
                guard carriedOver.isEmpty else { throw LibraryError("This preview was already imported.") }
                try library.save(deck)
                try source.each(
                    "SELECT kind,id,sort,flag,payload FROM objects WHERE parent=? AND deleted=0",
                    [.text(deck.id)]
                ) { row in
                    try Task.checkCancellation()
                    let kind = row.text(0)
                    let id = row.text(1)
                    switch kind {
                    case "card":
                        var card: Flashcard = try row.decode(4)
                        if let category = categories[id] { card.category = category }
                        try library.store(card)
                        imported += 1
                    case "schedule" where !keepScheduling: break
                    case "schedule", "media", "link":
                        try library.write(
                            Change(
                                kind: kind, id: id, parent: deck.id,
                                stamp: Date.now.timeIntervalSince1970, sort: row.real(2),
                                flag: row.int(3) != 0, payload: row.data(4)))
                    default: throw LibraryError("Unexpected object in the import preview.")
                    }
                }
            }
            try Task.checkCancellation()
            return ImportResult(decks: selected, count: imported, warnings: warnings)
        }
    }
}
