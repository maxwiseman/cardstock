import Foundation

extension Library {
    public func importText(_ input: String, name: String) throws -> ImportResult {
        let clean = input.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
        var headers = [String: String]()
        var body = clean[...]
        while body.first == "#", let end = body.firstIndex(of: "\n") {
            let parts = body[..<end].dropFirst().split(separator: ":", maxSplits: 1)
            if parts.count == 2 { headers[String(parts[0]).clean.lowercased()] = String(parts[1]).clean }
            body = body[body.index(after: end)...]
        }
        let separators: [String: Character] = [
            "tab": "\t", "comma": ",", "semicolon": ";", "space": " ", "pipe": "|", "colon": ":",
        ]
        let first = body.prefix(while: { $0 != "\n" })
        let choice = headers["separator"]?.lowercased() ?? ""
        let separator: Character =
            separators[choice] ?? choice.first
            ?? (first.contains("\t") ? "\t" : first.contains(";") && !first.contains(",") ? ";" : ",")
        let html = headers["html"]?.lowercased() == "true"
        func column(_ key: String) -> Int? {
            guard let value = Int(headers[key + " column"] ?? ""), value > 0 else { return nil }
            return value - 1
        }
        let deckColumn = column("deck")
        let tagColumn = column("tags")
        let ignored = Set([deckColumn, tagColumn, column("notetype"), column("guid")].compactMap { $0 })
        var count = 0
        var skipped = 0
        var diagrams = 0
        let ankiText = choice == "tab" && headers["html"] != nil
        var decks = [String: Deck]()
        // Anki's text export already declares its schema with directives. A
        // real first card can literally contain the words "front" and "back".
        var parsedHeader = !headers.isEmpty
        var conventionalTags: Int?
        var categoryColumn: Int?
        let start = Date.now
        return try db.transaction {
            try Delimited.read(body, separator: separator) { row in
                try Task.checkCancellation()
                guard row.contains(where: { !$0.clean.isEmpty }) else { return }
                func value(_ index: Int?) -> String {
                    guard let index, row.indices.contains(index) else { return "" }
                    return row[index].clean
                }
                let indices = row.indices.filter { !ignored.contains($0) }
                guard indices.count >= 2 else {
                    skipped += 1
                    return
                }
                let front = value(indices[0])
                let back = value(indices[1])
                if ankiText, AnkiImageOcclusion.isTextExport(front: front, back: back, html: html, columns: row.count) {
                    diagrams += 1
                    return
                }
                if !parsedHeader {
                    parsedHeader = true
                    if ["question", "front", "term"].contains(front.lowercased())
                        && ["answer", "back", "definition"].contains(back.lowercased())
                    {
                        categoryColumn = row.firstIndex { ["topic", "category"].contains($0.clean.lowercased()) }
                        conventionalTags = row.firstIndex { $0.clean.lowercased() == "tags" }
                        return
                    }
                }
                let q = html ? AnkiSide(front).text : front
                let a = html ? AnkiSide(back).text : back
                guard !q.isEmpty, !a.isEmpty else {
                    skipped += 1
                    return
                }
                let title = value(deckColumn).isEmpty ? (headers["deck"] ?? name) : value(deckColumn)
                let deck = decks[title] ?? Deck(name: title, theme: Theme.allCases[decks.count % Theme.allCases.count])
                if decks[title] == nil {
                    try save(deck)
                    decks[title] = deck
                }
                let metadata = AnkiTags(value(tagColumn ?? conventionalTags))
                let category = value(categoryColumn)
                try store(
                    Flashcard(
                        deckID: deck.id, front: q, back: a, tags: metadata.tags,
                        category: category.isEmpty ? metadata.category : category,
                        created: start.addingTimeInterval(Double(count) * 0.00001)))
                count += 1
            }
            var warnings = skipped == 0 ? [] : ["Skipped \(skipped) incomplete rows."]
            if diagrams > 0 {
                let rows = diagrams == 1 ? "row" : "rows"
                let notice =
                    "Skipped \(diagrams) image occlusion \(rows). Export an Anki deck package (.apkg) with media to include diagrams."
                guard count > 0 else { throw LibraryError(notice) }
                warnings.append(notice)
            }
            guard count > 0 else {
                throw LibraryError("No cards found. Use one row per card with front and back columns.")
            }
            return ImportResult(
                decks: decks.values.sorted { $0.name < $1.name }, count: count, warnings: warnings)
        }
    }

    public func exportText(deckID: String) throws -> String {
        var output = ""
        try exportRows(deckID) { output.append($0) }
        return output
    }

    /// Stage large text exports without building a second in-memory copy of the deck.
    public func exportText(deckID: String, to url: URL) throws {
        try Task.checkCancellation()
        try Data().write(to: url, options: .withoutOverwriting)
        do {
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            var buffer = Data()
            try exportRows(deckID) { line in
                buffer.append(contentsOf: line.utf8)
                if buffer.count >= 65_536 {
                    try file.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            try file.write(contentsOf: buffer)
            try file.synchronize()
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private func exportRows(_ deckID: String, emit: (String) throws -> Void) throws {
        _ = try deck(deckID)
        try emit("#separator:tab\n#html:false\n#tags column:3\n")
        try db.each(
            "SELECT payload FROM objects WHERE kind='card' AND parent=? AND deleted=0 ORDER BY sort,id",
            [.text(deckID)]
        ) { row in
            try Task.checkCancellation()
            let card = try row.decode(0, as: Flashcard.self)
            let fields = [MathMarkup(card.front).ankiText, MathMarkup(card.back).ankiText, AnkiTags.export(card)]
            try emit(
                fields.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: "\t")
                    + "\n")
        }
    }
}

private enum Delimited {
    static func read(_ input: Substring, separator: Character, emit: ([String]) throws -> Void) throws {
        var row: [String] = []
        var field = ""
        var quoted = false
        var i = input.startIndex
        while i < input.endIndex {
            let c = input[i]
            i = input.index(after: i)
            if c == "\"" && (quoted || field.isEmpty) {
                if quoted && i < input.endIndex && input[i] == "\"" {
                    field.append("\"")
                    i = input.index(after: i)
                } else {
                    quoted.toggle()
                }
            } else if !quoted && (c == separator || c == "\n") {
                row.append(field)
                field = ""
                if c == "\n" {
                    try emit(row)
                    row.removeAll(keepingCapacity: true)
                }
            } else {
                field.append(c)
            }
        }
        guard !quoted else { throw LibraryError("Unclosed quote in text file.") }
        if !row.isEmpty || !field.isEmpty { try emit(row + [field]) }
    }
}

/// Anki text has no native Cardstock category field. Carry it as a namespaced
/// tag so other tools still receive a conventional two-field note.
struct AnkiTags {
    static let prefix = "Cardstock::Category::"
    var tags = [String]()
    var category: String?

    init(_ input: String) {
        for tag in input.split(whereSeparator: { $0.isWhitespace }).map(String.init) {
            if tag.hasPrefix(Self.prefix), let value = String(tag.dropFirst(Self.prefix.count)).removingPercentEncoding
            {
                category = value
            } else {
                tags.append(tag)
            }
        }
    }
    static func export(_ card: Flashcard) -> String {
        var tags = card.tags
        if let value = card.category?.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            tags.append(prefix + value)
        }
        return tags.joined(separator: " ")
    }
}
