import FSRS
import Foundation

extension Library {
    public func importFile(_ url: URL) throws -> ImportResult {
        try importFile(url, images: .offline)
    }

    func importFile(_ url: URL, images: AnkiImagePolicy) throws -> ImportResult {
        let name = url.deletingPathExtension().lastPathComponent
        switch url.pathExtension.lowercased() {
        case "csv", "tsv", "txt":
            return try importText(String(contentsOf: url, encoding: .utf8), name: name)
        case "anki2", "anki21":
            return try importAnki(url, name: name, archive: nil, images: images)
        case "apkg", "colpkg":
            let archive = try AnkiArchive(url: url)
            let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            let temp = folder.appending(path: "collection.sqlite")
            try archive.database(to: temp)
            return try importAnki(temp, name: name, archive: archive, images: images)
        default:
            throw LibraryError("Choose an Anki package, collection, CSV or tab-separated text file.")
        }
    }

    private func importAnki(
        _ url: URL, name: String, archive: AnkiArchive?, images: AnkiImagePolicy
    ) throws -> ImportResult {
        let source = try Database(url: url, readOnly: true, immutable: archive != nil)
        let schema = try AnkiSchema(db: source)
        var decks = [Int: Deck]()
        var media = [String: String]()
        var linked = Set<URL>()
        var linkedBytes = 0
        var validDiagrams = [String: Bool]()
        var warnings = Set<String>()
        var count = 0
        var skipped = 0
        var unsupportedDiagrams = 0
        var missingDiagrams = 0
        let created = Date.now
        let query = """
            SELECT c.did, c.ord, n.mid, n.flds, n.tags, c.reps, c.ivl, c.lapses,
                   c.due, c.queue, c.data, (SELECT max(id) FROM revlog WHERE cid=c.id), c.nid
            FROM cards c JOIN notes n ON n.id=c.nid ORDER BY c.nid, c.did, c.id
            """
        func attachment(_ filename: String?, deck: Deck, audio: Bool = false, diagram: Bool = false) throws -> String? {
            guard let filename else { return nil }
            let key = deck.id + "/" + filename
            let cached = media[key]
            if diagram, validDiagrams[filename] == false { return nil }
            if let cached, !diagram || validDiagrams[filename] == true { return cached }
            // The same file may have been imported as ordinary media first.
            var bytes = try cached.flatMap { try self.media($0) } ?? archive?.media(filename)
            if bytes == nil, !audio, let url = AnkiImageLinks.url(filename) {
                if case .downloaded(let files) = images, let file = files[url] {
                    let data = try Data(contentsOf: file)
                    linkedBytes += data.count
                    guard linkedBytes <= AnkiImageLinks.byteLimit else {
                        throw LibraryError("Linked images exceed the import size limit.")
                    }
                    bytes = data
                } else {
                    linked.insert(url)
                    guard linked.count <= 10_000 else { throw LibraryError("Too many linked images in one package.") }
                    return nil
                }
            }
            guard let data = bytes, !data.isEmpty else {
                if diagram {
                    validDiagrams[filename] = false
                } else {
                    warnings.insert("Some referenced media was missing.")
                }
                return nil
            }
            if diagram, validDiagrams[filename] == nil {
                let valid = (try? DiagramImage(data: data)) != nil
                validDiagrams[filename] = valid
                guard valid else { return nil }
            }
            if let cached { return cached }
            let id = try addMedia(data, deckID: deck.id)
            media[key] = id
            return id
        }
        return try db.transaction {
            var previousNote: Int?
            var previousDeck: Int?
            var content = AnkiNote.ordinary([])
            var siblings: [String] = []
            try source.each(query) { row in
                try Task.checkCancellation()
                let did = row.int(0)
                let ord = row.int(1)
                guard (0..<Int.max).contains(ord) else {
                    skipped += 1
                    return
                }
                let model = row.int(2)
                let note = row.int(12)
                if note != previousNote {
                    content = AnkiNote(row.text(3), layout: schema.diagrams[model])
                }
                if note != previousNote || did != previousDeck {
                    siblings.removeAll(keepingCapacity: true)
                    previousNote = note
                    previousDeck = did
                }
                let deckName = schema.decks[did] ?? name
                let deck =
                    decks[did]
                    ?? Deck(
                        name: deckName == "Default" ? name : deckName,
                        theme: Theme.allCases[decks.count % Theme.allCases.count])
                let metadata = AnkiTags(row.text(4))
                var card = Flashcard(
                    deckID: deck.id, front: "", back: "",
                    tags: metadata.tags, category: metadata.category,
                    created: created.addingTimeInterval(Double(count) * 0.00001))
                switch content {
                case .ordinary(let fields):
                    let raw = schema.render(model: model, ordinal: ord, fields: fields, tags: row.text(4))
                    let question = AnkiSide(raw.0)
                    let answer = AnkiSide(raw.1)
                    if question.multiple || answer.multiple {
                        warnings.insert("Only the first image and audio clip on each side were imported.")
                    }
                    card.front = question.text
                    card.back = answer.text
                    card.frontImage = try attachment(question.image, deck: deck)
                    card.backImage = try attachment(answer.image, deck: deck)
                    card.frontAudio = try attachment(question.audio, deck: deck, audio: true)
                    card.backAudio = try attachment(answer.audio, deck: deck, audio: true)
                case .unsupportedDiagram:
                    unsupportedDiagrams += 1
                    return
                case .diagram(let diagram):
                    guard let mask = diagram.masks[ord] else {
                        unsupportedDiagrams += 1
                        return
                    }
                    guard let image = try attachment(diagram.image, deck: deck, diagram: true) else {
                        missingDiagrams += 1
                        return
                    }
                    card.front = diagram.prompt
                    card.frontImage = image
                    card.backImage = image
                    card.occlusion = mask
                    warnings.insert(
                        "Anki diagram answers are in the image. Add text labels to enable automatic grading.")
                    if diagram.omitsExtras {
                        warnings.insert("Back Extra and Comments on image occlusion notes weren’t copied.")
                    }
                }
                guard !card.front.isEmpty || card.frontImage != nil || card.frontAudio != nil,
                    !card.back.isEmpty || card.backImage != nil || card.backAudio != nil
                else {
                    skipped += 1
                    return
                }
                if decks[did] == nil {
                    try save(deck)
                    decks[did] = deck
                }
                try store(card)
                // Reversals and cloze siblings often give one another away.
                // Keep only this note's IDs in memory, even on large imports.
                if siblings.count < 20 {
                    for id in siblings { try setLink(from: card, to: id, active: true) }
                    siblings.append(card.id)
                } else {
                    warnings.insert("Only the first 20 cards from each note in a deck were automatically linked.")
                }
                let repetitions = min(10_000_000, row.int(5))
                if repetitions > 0 {
                    let interval = min(36500, max(1, row.int(6)))
                    let lapses = min(repetitions, max(0, row.int(7)))
                    let next = row.int(9) == 1 ? row.real(8) : schema.epoch + row.real(8) * 86400
                    let last =
                        row.isNull(11)
                        ? min(created.timeIntervalSince1970, next - Double(interval) * 86400) : row.real(11) / 1000
                    let state = (try? JSONSerialization.jsonObject(with: row.data(10))) as? [String: Any]
                    var schedule = Schedule()
                    schedule.correct = repetitions - lapses
                    schedule.misses = lapses
                    schedule.due = Date(
                        timeIntervalSince1970: min(created.timeIntervalSince1970 + 36500 * 86400, max(0, next)))
                    schedule.memory = Card(
                        due: schedule.due,
                        stability: min(36500, max(0.01, state?["s"] as? Double ?? Double(interval))),
                        difficulty: min(10, max(1, state?["d"] as? Double ?? 5)),
                        scheduledDays: Double(interval), reps: repetitions,
                        lapses: lapses,
                        state: .review,
                        lastReview: Date(timeIntervalSince1970: min(created.timeIntervalSince1970, max(0, last))))
                    try put(schedule, kind: "schedule", id: card.id, parent: deck.id, date: schedule.due)
                    warnings.insert(
                        "Existing review intervals were approximated. Anki history and suspension flags aren’t copied.")
                }
                count += 1
            }
            if !linked.isEmpty {
                switch images {
                case .detect:
                    throw AnkiImageLinks(urls: linked, canSkip: count > 0)
                case .offline:
                    warnings.insert(
                        "Linked images weren’t included in the file. Download them or export with media included.")
                case .downloaded:
                    let noun = linked.count == 1 ? "image" : "images"
                    warnings.insert(
                        "Couldn’t download \(linked.count) linked \(noun). Check your connection and try again.")
                }
            }
            if unsupportedDiagrams > 0 {
                let cards = unsupportedDiagrams == 1 ? "card" : "cards"
                warnings.insert(
                    "Skipped \(unsupportedDiagrams) image occlusion \(cards). Use Anki’s Hide One mode with one unrotated rectangle per target, no overlays and a text-only header."
                )
            }
            if missingDiagrams > 0 {
                let cards = missingDiagrams == 1 ? "card" : "cards"
                warnings.insert(
                    "Skipped \(missingDiagrams) diagram \(cards) with missing or unreadable images. Export a package with media included."
                )
            }
            guard count > 0 else {
                if !linked.isEmpty || unsupportedDiagrams + missingDiagrams > 0 {
                    throw LibraryError(warnings.sorted().joined(separator: " "))
                }
                throw LibraryError("No supported cards with two usable sides were found.")
            }
            if skipped > 0 { warnings.insert("Skipped \(skipped) incomplete or unsupported cards.") }
            return ImportResult(
                decks: decks.values.sorted { $0.name < $1.name }, count: count, warnings: warnings.sorted())
        }
    }
}

private struct AnkiSchema {
    var decks = [Int: String]()
    var names = [Int: [Int: String]]()
    var templates = [Int: [Int: (String, String)]]()
    var diagrams = [Int: AnkiImageOcclusion.Layout]()
    var epoch = 0.0

    init(db: Database) throws {
        epoch = try db.query("SELECT crt FROM col") { $0.real(0) }.first ?? 0
        let modern = try db.query("SELECT name FROM sqlite_master WHERE type='table' AND name='notetypes'") {
            $0.text(0)
        }
        if !modern.isEmpty {
            try db.each("SELECT id,name FROM decks NOT INDEXED") { row in
                decks[row.int(0)] = row.text(1).replacingOccurrences(of: "\u{1f}", with: "::")
            }
            // Anki notetypes.proto stores original_stock_kind at field 9
            // of Notetype.Config, and tag at field 10 of Field.Config.
            try db.each("SELECT id,config FROM notetypes NOT INDEXED") { row in
                if try Protobuf.integer(9, in: row.data(1)) == AnkiImageOcclusion.stockKind {
                    diagrams[row.int(0)] = .init()
                }
            }
            try db.each("SELECT ntid,ord,name,config FROM fields NOT INDEXED") { row in
                let id = row.int(0)
                names[id, default: [:]][row.int(1)] = row.text(2)
                if diagrams[id] != nil {
                    let tag = try Protobuf.integer(10, in: row.data(3))
                    diagrams[id]?.add(tag: tag, index: row.int(1))
                }
            }
            try db.each("SELECT ntid,ord,config FROM templates NOT INDEXED") { row in
                let proto = try Protobuf.fields(row.data(2))
                if let front = proto[1]?.first, let back = proto[2]?.first {
                    templates[row.int(0), default: [:]][row.int(1)] = (
                        String(decoding: front, as: UTF8.self), String(decoding: back, as: UTF8.self)
                    )
                }
            }
        } else {
            typealias Map = [String: Any]
            try db.each("SELECT decks,models FROM col") { row in
                let deckMap = try JSONSerialization.jsonObject(with: row.data(0)) as? [String: Map]
                for (key, obj) in deckMap ?? [:] {
                    if let id = Int(key) { decks[id] = obj["name"] as? String }
                }
                let modelMap = try JSONSerialization.jsonObject(with: row.data(1)) as? [String: Map]
                for (key, obj) in modelMap ?? [:] {
                    guard let id = Int(key) else { continue }
                    if obj["originalStockKind"] as? Int == AnkiImageOcclusion.stockKind {
                        diagrams[id] = .init()
                    }
                    for (i, field) in (obj["flds"] as? [Map] ?? []).enumerated() {
                        let index = field["ord"] as? Int ?? i
                        names[id, default: [:]][index] = field["name"] as? String
                        diagrams[id]?.add(tag: field["tag"] as? Int, index: index)
                    }
                    for (i, template) in (obj["tmpls"] as? [Map] ?? []).enumerated() {
                        if let q = template["qfmt"] as? String, let a = template["afmt"] as? String {
                            templates[id, default: [:]][template["ord"] as? Int ?? i] = (q, a)
                        }
                    }
                }
            }
        }
        // Some exporters lose the original stock metadata. Treat these as
        // unsupported instead of rendering Anki's interactive canvas as text.
        for (id, versions) in templates where diagrams[id] == nil {
            if versions.values.contains(where: { $0.0.contains("image-occlusion-canvas") }) {
                diagrams[id] = .init()
            }
        }
    }

    func render(model: Int, ordinal: Int, fields: [String], tags: String) -> (String, String) {
        var values = ["Tags": tags, "FrontSide": ""]
        for (index, field) in fields.enumerated() {
            if let key = names[model]?[index] { values[key] = field }
        }
        func expand(_ input: String, question: Bool) -> String {
            var template = input
            if !question,
                let separator = template.range(
                    of: #"(?i)<hr\b[^>]*\bid\s*=\s*['"]?answer['"]?[^>]*>"#, options: .regularExpression)
            {
                template = String(template[separator.upperBound...])
            }
            for _ in 0..<6 where template.contains("{{#") || template.contains("{{^") {
                template = template.replacing(/(?s)\{\{([#\^])([^{}]+)\}\}(.*?)\{\{\/\2\}\}/) { m in
                    let present = !(values[String(m.2)] ?? "").clean.isEmpty
                    return present == (m.1 == "#") ? String(m.3) : ""
                }
            }
            return template.replacing(/\{\{([^{}]+)\}\}/) { m in
                let token = String(m.1)
                let key = token.split(separator: ":").last.map(String.init) ?? ""
                if token.hasPrefix("type:") && question { return "" }
                let field = values[key] ?? ""
                if token.contains("cloze:") {
                    return field.replacing(/(?s)\{\{c(\d+)::(.*?)\}\}/) { deletion in
                        let pieces = deletion.2.components(separatedBy: "::")
                        if question && Int(deletion.1) == ordinal + 1 {
                            return pieces.count > 1 ? "[\(pieces[1])]" : "[…]"
                        }
                        return pieces[0]
                    }
                }
                return field
            }
        }
        if let template = templates[model]?[ordinal] ?? templates[model]?[0] {
            return (expand(template.0, question: true), expand(template.1, question: false))
        }
        return (fields.first ?? "", fields.dropFirst().joined(separator: "\n"))
    }
}

struct AnkiSide {
    let text: String
    let image: String?
    let audio: String?
    let multiple: Bool

    init(_ html: String) {
        let safe = html.replacing(/(?is)<(script|style)\b[^>]*>.*?<\/\1>/, with: "")
        let images = safe.matches(of: /(?i)<img\b[^>]*?\bsrc\s*=\s*["']?([^"'>]+)["']?[^>]*>/)
        let sounds = safe.matches(of: /\[sound:([^\]]+)\]/)
        image = images.first.map {
            let source = Self.unescape(String($0.1))
            // Keep reserved characters escaped in signed URLs. Anki filenames use decoded names.
            return source.lowercased().hasPrefix("https://") ? source : source.removingPercentEncoding ?? source
        }
        audio = sounds.first.map { String($0.1) }
        multiple = images.count > 1 || sounds.count > 1
        let plain = safe.replacing(/\[sound:[^\]]+\]/, with: "")
            .replacing(/(?i)<(?:br|hr|\/div|\/p|\/li)\b[^>]*>/, with: "\n")
            .replacing(/<\/?[a-zA-Z][^>]*>/, with: "")
        text = Self.unescape(plain).replacing(/\n{3,}/, with: "\n\n").clean
    }

    private static func unescape(_ text: String) -> String {
        let entities = [
            "lt": "<", "gt": ">", "amp": "&", "nbsp": " ", "quot": "\"", "apos": "'", "ndash": "–", "mdash": "—",
            "times": "×", "deg": "°",
        ]
        return text.replacing(/&(#?[a-zA-Z0-9]+);/) { m in
            let key = String(m.1)
            if let known = entities[key] { return known }
            if key.hasPrefix("#") {
                let hex = key.lowercased().hasPrefix("#x")
                if let value = UInt32(key.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10),
                    let scalar = UnicodeScalar(value)
                {
                    return String(scalar)
                }
            }
            return String(m.0)
        }
    }
}
