import CryptoKit
import Foundation
import ZIPFoundation

extension Library {
    /// Write a new, unscheduled Anki deck package. Call on a background
    /// connection with a fresh destination in an existing directory.
    public func exportAnki(_ deckID: String, to url: URL) throws {
        let files = FileManager.default
        guard url.isFileURL, !files.fileExists(atPath: url.path) else {
            throw LibraryError("Choose a new file for the Anki package.")
        }
        try Task.checkCancellation()
        let folder = url.deletingLastPathComponent().appending(path: UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let package = folder.appending(path: "deck.apkg")
        let database = folder.appending(path: "collection.anki2")
        try AnkiExport(library: self, package: package).write(deckID: deckID, to: database)
        try Task.checkCancellation()
        try files.moveItem(at: package, to: url)
    }
}

/// Anki's legacy deck interchange format is a schema-11 SQLite database,
/// a JSON media index and numbered files in a ZIP. No Anki runtime is needed.
private final class AnkiExport {
    let library: Library
    let archive: Archive
    private var media = [String: String]()
    private var filenames = Set<String>()
    private var attachments = [String: String]()
    private var mediaBytes = 0

    init(library: Library, package: URL) throws {
        self.library = library
        archive = try Archive(url: package, accessMode: .create)
    }

    func write(deckID: String, to database: URL) throws {
        try writeCollection(deckID: deckID, to: database)
        try Task.checkCancellation()
        let properties = try database.resourceValues(forKeys: [.fileSizeKey])
        let index = try JSONEncoder().encode(media)
        guard (properties.fileSize ?? 0) <= 1_000_000_000, index.count <= 32_000_000 else {
            throw LibraryError("Split this deck into smaller decks before exporting.")
        }
        try archive.addEntry(with: "collection.anki2", fileURL: database, compressionMethod: .deflate)
        try addFile("media", data: index)
    }

    private func writeCollection(deckID: String, to database: URL) throws {
        // A deferred read snapshot keeps cards and media consistent, even if
        // another window or agent edits the library while the ZIP is built.
        try library.db.run("BEGIN DEFERRED")
        defer { try? library.db.run("ROLLBACK") }
        let deck = try library.deck(deckID)
        let filter = "FROM objects WHERE kind='card' AND parent=? AND deleted=0"
        let count = try library.db.query("SELECT count(*) \(filter)", [.text(deckID)]) { $0.int(0) }.first ?? 0
        guard count > 0 else { throw LibraryError("Add cards to this deck before exporting.") }
        let target = try Database(url: database)
        // Ship a single self-contained database, without WAL sidecars.
        try target.run("PRAGMA journal_mode=DELETE")
        let now = Int(Date.now.timeIntervalSince1970 * 1000)
        try target.transaction {
            try Self.createCollection(target, name: deck.name, deckID: now, next: count + 1)
            var position = 0
            try library.db.each("SELECT payload \(filter) ORDER BY sort,id", [.text(deckID)]) { row in
                try Task.checkCancellation()
                let card = try row.decode(0, as: Flashcard.self)
                let front = try field(card, front: true)
                let back = try field(card, front: false)
                let tags = AnkiTags.export(card)
                guard
                    ![front.html, back.html, tags, card.id].contains(where: {
                        $0.contains("\0") || $0.contains("\u{1f}")
                    })
                else {
                    throw LibraryError("Remove control characters from the card text or tags before exporting.")
                }
                // Schema 11 specifies the first four SHA-1 bytes for the
                // duplicate-search index. Keep each note's GUID across exports.
                let checksum = Insecure.SHA1.hash(data: Data(front.plain.utf8)).prefix(4).reduce(0) {
                    ($0 << 8) | Int($1)
                }
                let id = now - count + position
                position += 1
                try target.run(
                    "INSERT INTO notes VALUES (?,?,?,?,-1,?,?,?,?,0,'')",
                    [
                        .int(id), .text(card.id), .int(Self.modelID), .int(now / 1000),
                        .text(tags.isEmpty ? "" : " \(tags) "), .text(front.html + "\u{1f}" + back.html),
                        .text(front.plain), .int(checksum),
                    ])
                try target.run(
                    "INSERT INTO cards VALUES (?,?,?,0,?,-1,0,0,?,0,0,0,0,0,0,0,0,'')",
                    [.int(id), .int(id), .int(now), .int(now / 1000), .int(position)])
            }
        }
    }

    private func field(_ card: Flashcard, front: Bool) throws -> (html: String, plain: String) {
        let text = MathMarkup(front ? card.front : card.back).ankiText
            .replacing("\r\n", with: "\n").replacing("\r", with: "\n")
        var plain = text.replacing("\n", with: "")
        var html = text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
            .replacing("[sound:", with: "&#91;sound:").replacing("{{c", with: "&#123;{c")
            .replacing("\n", with: "<br>")
        if let id = front ? card.frontImage : card.backImage {
            let file = try attachment(id, audio: false, mask: card.occlusion, revealed: !front)
            html += (html.isEmpty ? "" : "<br>") + "<img src=\"\(file)\">"
            plain += " \(file) "
        }
        if let id = front ? card.frontAudio : card.backAudio {
            let file = try attachment(id, audio: true)
            html += "[sound:\(file)]"
            plain += "[sound:\(file)]"
        }
        return (html, plain)
    }

    private func attachment(_ id: String, audio: Bool, mask: OcclusionMask? = nil, revealed: Bool = false) throws
        -> String
    {
        let key = (audio ? "audio/" : "image/") + id
        if mask == nil, let existing = attachments[key] { return existing }
        guard let original = try library.media(id), !original.isEmpty else {
            throw LibraryError(
                "A card attachment is missing. Wait for sync or replace the attachment before exporting.")
        }
        let (data, ext) =
            try audio
            ? (original, AnkiExportMedia.audioExtension(original))
            : AnkiExportMedia.picture(original, mask: mask, revealed: revealed)
        // Use portable, stable names so repeated exports can share Anki's
        // media files. Never put user-supplied paths into the archive.
        let digest = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
        let name = "cardstock-\(digest).\(ext)"
        if mask == nil { attachments[key] = name }
        guard filenames.insert(name).inserted else { return name }
        mediaBytes += data.count
        guard data.count <= 20_000_000, mediaBytes < 2_000_000_000 else {
            throw LibraryError("Use attachments under 20 MB and keep the exported media under 2 GB.")
        }
        let path = String(media.count)
        try addFile(path, data: data)
        media[path] = name
        return name
    }

    private func addFile(_ path: String, data: Data) throws {
        try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count)) { offset, size in
            try Task.checkCancellation()
            return data.subdata(in: Int(offset)..<(Int(offset) + size))
        }
    }

    // This fixed ID identifies the same editable two-field model across decks.
    private static let modelID = 1_754_278_335_083

    private static func createCollection(_ db: Database, name: String, deckID: Int, next: Int) throws {
        for statement in [
            """
            CREATE TABLE col(id INTEGER PRIMARY KEY, crt INTEGER, mod INTEGER, scm INTEGER, ver INTEGER,
              dty INTEGER, usn INTEGER, ls INTEGER, conf TEXT, models TEXT, decks TEXT, dconf TEXT, tags TEXT)
            """,
            """
            CREATE TABLE notes(id INTEGER PRIMARY KEY, guid TEXT, mid INTEGER, mod INTEGER, usn INTEGER,
              tags TEXT, flds TEXT, sfld INTEGER, csum INTEGER, flags INTEGER, data TEXT)
            """,
            """
            CREATE TABLE cards(id INTEGER PRIMARY KEY, nid INTEGER, did INTEGER, ord INTEGER, mod INTEGER, usn INTEGER,
              type INTEGER, queue INTEGER, due INTEGER, ivl INTEGER, factor INTEGER, reps INTEGER, lapses INTEGER,
              left INTEGER, odue INTEGER, odid INTEGER, flags INTEGER, data TEXT)
            """,
            """
            CREATE TABLE revlog(id INTEGER PRIMARY KEY, cid INTEGER, usn INTEGER, ease INTEGER, ivl INTEGER,
              lastIvl INTEGER, factor INTEGER, time INTEGER, type INTEGER)
            """,
            "CREATE TABLE graves(usn INTEGER, oid INTEGER, type INTEGER)",
        ] { try db.run(statement) }
        let deck: [String: Any] = [
            "id": deckID, "name": name, "mod": deckID / 1000, "usn": -1, "dyn": 0, "conf": 1, "desc": "",
            "lrnToday": [0, 0], "revToday": [0, 0], "newToday": [0, 0], "timeToday": [0, 0],
            "collapsed": false, "browserCollapsed": false, "extendNew": 0, "extendRev": 0,
        ]
        let decks = try JSONSerialization.data(withJSONObject: [String(deckID): deck])
        let model = """
            {"\(modelID)":{"id":\(modelID),"name":"Cardstock Basic","type":0,"mod":0,"usn":-1,"sortf":0,"did":null,
              "flds":[{"name":"Front","ord":0,"font":"Helvetica","size":20,"sticky":false,"rtl":false},
                      {"name":"Back","ord":1,"font":"Helvetica","size":20,"sticky":false,"rtl":false}],
              "tmpls":[{"name":"Review","ord":0,"qfmt":"{{Front}}","afmt":"{{FrontSide}}<hr id=answer>{{Back}}"}],
              "css":".card{font:22px sans-serif;text-align:center} img{max-width:100%;height:auto}",
              "latexPre":"","latexPost":"","req":[[0,"any",[0]]]}}
            """
        // Include a default preset for Anki's optional “Import deck presets”.
        let preset = """
            {"1":{"id":1,"mod":0,"name":"Default","usn":0,"dyn":false,"maxTaken":60,"timer":0,"autoplay":true,
              "replayq":true,"new":{"perDay":20,"delays":[1,10],"ints":[1,4,0],"initialFactor":2500,"order":1,"bury":false},
              "rev":{"perDay":200,"ivlFct":1,"ease4":1.3,"maxIvl":36500,"hardFactor":1.2,"bury":false},
              "lapse":{"delays":[10],"leechAction":1,"leechFails":8,"minInt":1,"mult":0}}}
            """
        try db.run(
            "INSERT INTO col VALUES (1,?,?,?,11,0,0,0,?,?,?,?,'{}')",
            [
                .int(deckID / 1000), .int(deckID), .int(deckID), .text("{\"nextPos\":\(next),\"schedVer\":2}"),
                .text(model), .text(String(decoding: decks, as: UTF8.self)), .text(preset),
            ])
    }
}
