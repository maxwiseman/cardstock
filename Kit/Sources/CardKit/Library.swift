import Foundation

/// Use one connection per execution context. The desktop app, importer and stdio
/// server share a WAL database, never an in-memory snapshot of the library.
public final class Library {
    let db: Database
    public let url: URL

    public static var defaultURL: URL {
        if let path = ProcessInfo.processInfo.environment["CARDSTOCK_DB"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return URL.applicationSupportDirectory.appending(path: "Cardstock/Library.sqlite")
    }

    public init(url: URL = Library.defaultURL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        db = try Database(url: url)
        try db.registerCardSearch()
        try db.run(
            """
            CREATE TABLE IF NOT EXISTS objects (
                kind TEXT NOT NULL, id TEXT NOT NULL, parent TEXT NOT NULL,
                stamp REAL NOT NULL, revision TEXT NOT NULL, deleted INTEGER NOT NULL,
                sort REAL NOT NULL, flag INTEGER NOT NULL, payload BLOB, dirty INTEGER NOT NULL,
                PRIMARY KEY(kind,id)
            )
            """)
        try db.run("CREATE INDEX IF NOT EXISTS grouped ON objects(kind,deleted,parent,sort,id)")
        try db.run(
            """
            CREATE INDEX IF NOT EXISTS topics ON objects(parent,coalesce(json_extract(CAST(payload AS TEXT),'$.category'),''),id)
            WHERE kind='card' AND deleted=0
            """)
        try db.run("CREATE INDEX IF NOT EXISTS changes ON objects(dirty,kind,id)")
        try db.run(
            """
            CREATE INDEX IF NOT EXISTS recent_attempts ON objects(sort DESC,id DESC,parent)
            WHERE kind IN ('review','quiz','written') AND deleted=0
            """)
        for endpoint in ["a", "b"] {
            try db.run(
                """
                CREATE INDEX IF NOT EXISTS linked_\(endpoint) ON objects(json_extract(CAST(payload AS TEXT),'$.\(endpoint)'))
                WHERE kind='link' AND deleted=0 AND flag=1
                """)
        }
        try db.run(
            """
            CREATE INDEX IF NOT EXISTS attempts_by_card ON objects(
                json_extract(CAST(payload AS TEXT),'$.cardID'), sort DESC
            ) WHERE kind IN ('review','written','quiz') AND deleted=0
            """)
        try db.run("CREATE TABLE IF NOT EXISTS metadata (key TEXT PRIMARY KEY, value BLOB NOT NULL)")
    }

    public func hasPendingChanges() throws -> Bool {
        try !db.query("SELECT 1 FROM objects WHERE dirty=1 LIMIT 1") { $0.int(0) }.isEmpty
    }

    public func dataVersion() throws -> Int {
        try db.query("PRAGMA data_version") { $0.int(0) }.first ?? 0
    }

    func metadata(_ key: String) throws -> Data? {
        try db.query("SELECT value FROM metadata WHERE key=?", [.text(key)]) { $0.data(0) }.first
    }

    func setMetadata(_ key: String, _ value: Data) throws {
        try db.run("INSERT OR REPLACE INTO metadata VALUES(?,?)", [.text(key), .blob(value)])
    }

    func put<T: Encodable>(
        _ object: T, kind: String, id: String, parent: String = "",
        date: Date, flag: Bool = false, stamp: Date = .now
    ) throws {
        let data = try JSONEncoder().encode(object)
        guard data.count < 800_000 else {
            throw LibraryError("This item is too large. Shorten its text or use an attachment.")
        }
        try write(
            Change(
                kind: kind, id: id, parent: parent, stamp: stamp.timeIntervalSince1970,
                sort: date.timeIntervalSince1970, flag: flag, payload: data))
    }

    func read<T: Decodable>(_ kind: String, _ id: String) throws -> T? {
        try db.query(
            "SELECT payload FROM objects WHERE kind=? AND id=? AND deleted=0",
            [.text(kind), .text(id)]
        ) { try $0.decode(0, as: T.self) }.first
    }

    func tombstone(_ kind: String, id: String) throws {
        try db.run(
            """
            UPDATE objects SET stamp=?,revision=?,deleted=1,dirty=1,payload=NULL
            WHERE kind=? AND id=? AND deleted=0
            """, [.real(Date.now.timeIntervalSince1970), .text(UUID().uuidString), .text(kind), .text(id)])
    }

    public func deck(_ id: String) throws -> Deck {
        guard let deck: Deck = try read("deck", id) else { throw LibraryError("Deck not found.") }
        return deck
    }

    public func card(_ id: String) throws -> Flashcard {
        guard let card: Flashcard = try read("card", id) else { throw LibraryError("Card not found.") }
        _ = try deck(card.deckID)
        return card
    }

    public func item(_ id: String) throws -> StudyItem {
        try StudyItem(card: card(id), schedule: schedule(id))
    }

    public func schedule(_ id: String) throws -> Schedule? { try read("schedule", id) }

    public func save(_ deck: Deck) throws {
        var value = deck
        value.name = deck.name.clean
        guard !value.name.isEmpty, value.name.count <= 160 else {
            throw LibraryError("Use a deck name between 1 and 160 characters.")
        }
        for language in [value.frontLanguage, value.backLanguage].compactMap({ $0 }) {
            guard language.utf8.count <= 40, language.wholeMatch(of: /[a-zA-Z]{2,3}(?:-[A-Za-z0-9]{2,8})*/) != nil
            else {
                throw LibraryError("Use a language code such as fr-FR or en-US.")
            }
        }
        try put(value, kind: "deck", id: value.id, date: value.created, flag: value.isBank)
    }

    public func save(_ card: Flashcard) throws {
        try db.transaction {
            _ = try deck(card.deckID)
            try store(card)
        }
    }

    func normalized(_ card: Flashcard) throws -> Flashcard {
        var value = card
        try value.formula?.validate()
        if value.occlusion != nil
            && (value.frontImage == nil || value.frontImage != value.backImage || value.formula != nil)
        {
            throw LibraryError("A hidden label needs the same diagram on both sides.")
        }
        value.front = value.front.clean
        value.back = value.back.clean
        value.category = card.category?.clean
        if value.category?.isEmpty == true { value.category = nil }
        guard (value.category?.count ?? 0) <= 100 else {
            throw LibraryError("Use at most 100 characters for a category.")
        }
        let hints = (card.hints ?? []).map(\.clean).filter { !$0.isEmpty }
        guard hints.count <= 5, hints.allSatisfy({ $0.count <= 300 }) else {
            throw LibraryError("You can use up to five hints of 300 characters each.")
        }
        value.hints = hints.isEmpty ? nil : hints
        let source = card.source?.clean ?? ""
        guard source.count <= 1000 else { throw LibraryError("Keep the source under 1,000 characters.") }
        value.source = source.isEmpty ? nil : source
        value.distractors = try QuizChoices.validated(value.distractors ?? [], answer: value.back)
        try value.normalizeExplanations()
        value.tags = Array(Set(value.tags.map(\.clean).filter { !$0.isEmpty })).sorted()
        guard !value.front.isEmpty || value.frontImage != nil || value.frontAudio != nil,
            !value.back.isEmpty || value.backImage != nil || value.backAudio != nil
        else {
            throw LibraryError("Fill in both sides of the card.")
        }
        return value
    }

    func store(_ card: Flashcard, stamp: Date = .now) throws {
        let value = try normalized(card)
        try put(
            value, kind: "card", id: value.id, parent: value.deckID,
            date: value.created, flag: value.starred, stamp: stamp)
    }

    public func saveCards(_ cards: [Flashcard]) throws {
        try db.transaction {
            for id in Set(cards.map(\.deckID)) { _ = try deck(id) }
            for card in cards { try store(card) }
        }
    }

    public func deleteCard(_ id: String) throws {
        try db.transaction {
            let card = try card(id)
            try replaceLinks(of: card, with: [])
            try tombstone("card", id: id)
            try tombstone("schedule", id: id)
            try tombstone("note", id: id)
        }
    }

    public func deleteDeck(_ id: String) throws {
        try db.transaction {
            try tombstone("deck", id: id)
            try db.run(
                """
                UPDATE objects SET stamp=?,revision=hex(randomblob(16)),deleted=1,dirty=1,payload=NULL
                WHERE parent=? AND deleted=0 AND kind IN ('card','schedule','media','link','review','quiz','written','exam','note')
                """, [.real(Date.now.timeIntervalSince1970), .text(id)])
        }
    }

    public func media(_ id: String) throws -> Data? {
        try db.query("SELECT payload FROM objects WHERE kind='media' AND id=? AND deleted=0", [.text(id)]) {
            $0.data(0)
        }.first
    }

    @discardableResult
    public func addMedia(_ data: Data, deckID: String) throws -> String {
        guard !data.isEmpty, data.count <= 20_000_000 else { throw LibraryError("Attachments must be under 20 MB.") }
        let id = UUID().uuidString
        try write(
            Change(
                kind: "media", id: id, parent: deckID, stamp: Date.now.timeIntervalSince1970,
                sort: 0, flag: false, payload: data))
        return id
    }

    @discardableResult
    public func review(_ id: String, grade: Grade, at now: Date = .now, context: AttemptContext? = nil) throws
        -> Schedule
    {
        try db.transaction {
            let card = try card(id)
            let algorithm = try deck(card.deckID).algorithm
            let previous = try schedule(id) ?? Schedule(now: now)
            let grade: Grade = context?.assisted == true && grade.rawValue > Grade.hard.rawValue ? .hard : grade
            let updated = try previous.next(grade, algorithm: algorithm, at: now)
            let event = Review(
                cardID: id, deckID: card.deckID, grade: grade, date: now, algorithm: algorithm, context: context)
            try put(updated, kind: "schedule", id: id, parent: card.deckID, date: updated.due)
            try put(event, kind: "review", id: event.id, parent: card.deckID, date: now, flag: grade != .again)
            return updated
        }
    }
}

extension Library {
    public func summaries(now: Date = .now, limit: Int = 100_000, offset: Int = 0, banksOnly: Bool = false) throws
        -> [DeckSummary]
    {
        try db.query(
            """
            SELECT payload FROM objects WHERE kind='deck' AND deleted=0 AND (?=0 OR flag=1)
            ORDER BY sort DESC,id LIMIT ? OFFSET ?
            """, [.int(banksOnly ? 1 : 0), .int(limit), .int(offset)]
        ) { row in
            let deck: Deck = try row.decode(0)
            let stats = try db.query(
                """
                SELECT count(*),sum(s.sort <= ?),count(s.sort),sum(c.flag)
                FROM objects c LEFT JOIN objects s ON s.kind='schedule' AND s.id=c.id AND s.deleted=0
                WHERE c.kind='card' AND c.deleted=0 AND c.parent=?
                """, [.real(now.timeIntervalSince1970), .text(deck.id)]
            ) { ($0.int(0), $0.int(1), $0.int(2), $0.int(3)) }.first
            let previews = try db.query(
                """
                SELECT payload FROM objects WHERE kind='card' AND deleted=0 AND parent=? ORDER BY sort,id LIMIT 3
                """, [.text(deck.id)]
            ) { String(try $0.decode(0, as: Flashcard.self).front.prefix(180)) }
            return DeckSummary(
                deck: deck, total: stats?.0 ?? 0, due: stats?.1 ?? 0, reviewed: stats?.2 ?? 0,
                starred: stats?.3 ?? 0, previews: previews)
        }
    }

    public func items(
        deckID: String? = nil, filter: CardFilter = .all, search: String = "", category: String? = nil,
        limit: Int = 100, offset: Int = 0, random: Bool = false, excluding: [String] = [],
        readyOnly: Bool = false, now: Date = .now, withQuizContent: Bool = false
    ) throws -> [StudyItem] {
        var predicates = ["c.kind='card'", "c.deleted=0", "d.deleted=0"]
        var args: [Value] = []
        if let deckID {
            predicates.append("c.parent=?")
            args.append(.text(deckID))
        }
        if readyOnly || filter == .due {
            predicates.append(filter == .due ? "s.sort<=?" : "(s.sort IS NULL OR s.sort<=?)")
            args.append(.real(now.timeIntervalSince1970))
        }
        switch filter {
        case .all, .due: break
        case .unseen: predicates.append("s.sort IS NULL")
        case .starred: predicates.append("c.flag=1")
        }
        if let category {
            predicates.append("coalesce(json_extract(CAST(c.payload AS TEXT),'$.category'),'')=?")
            args.append(.text(category))
        }
        if withQuizContent {
            // Limit the second draw to cards that supply their own choices.
            // All scope filters apply before the random sample is taken.
            predicates.append(
                """
                (json_array_length(CAST(c.payload AS TEXT),'$.distractors') > 0
                 OR json_type(CAST(c.payload AS TEXT),'$.formula') = 'object')
                """)
        }
        let query = search.clean
        if !query.isEmpty {
            predicates.append(CardSearch.cardMatch)
            args.append(.text(query))
        }
        if !excluding.isEmpty {
            predicates.append(
                "c.id NOT IN (" + Array(repeating: "?", count: excluding.count).joined(separator: ",") + ")")
            args += excluding.map(Value.text)
        }
        let order =
            random ? "random()" : (readyOnly || filter == .due ? "s.sort IS NULL,s.sort,c.sort,c.id" : "c.sort,c.id")
        let sql = """
            WITH page AS MATERIALIZED (
                SELECT c.id AS key FROM objects c
                JOIN objects d ON d.kind='deck' AND d.id=c.parent
                LEFT JOIN objects s ON s.kind='schedule' AND s.id=c.id AND s.deleted=0
                WHERE \(predicates.joined(separator: " AND ")) ORDER BY \(order) LIMIT ? OFFSET ?
            )
            SELECT c.payload,s.payload FROM page JOIN objects c ON c.kind='card' AND c.id=page.key
            LEFT JOIN objects s ON s.kind='schedule' AND s.id=c.id AND s.deleted=0
            \(random ? "" : "ORDER BY " + order)
            """
        return try db.query(sql, args + [.int(max(0, limit)), .int(max(0, offset))], cancellable: !query.isEmpty) {
            row in
            StudyItem(card: try row.decode(0), schedule: row.isNull(1) ? nil : try row.decode(1))
        }
    }

}

extension Library {
    /// Stage picked files only when the entire edit can be saved.
    public func commit(
        _ draft: Flashcard, images: [Bool: Data] = [:], audio: [Bool: Data] = [:], related: Set<String>? = nil
    ) throws {
        try db.transaction {
            _ = try deck(draft.deckID)
            var card = draft
            if let data = images[true] { card.frontImage = try addMedia(data, deckID: card.deckID) }
            if let data = images[false] { card.backImage = try addMedia(data, deckID: card.deckID) }
            if let data = audio[true] { card.frontAudio = try addMedia(data, deckID: card.deckID) }
            if let data = audio[false] { card.backAudio = try addMedia(data, deckID: card.deckID) }
            try store(card)
            if let related { try replaceLinks(of: card, with: related) }
        }
    }
}
