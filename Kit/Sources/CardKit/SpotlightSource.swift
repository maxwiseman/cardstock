import Foundation

/// A read-only view of the library for system search and the Shortcuts
/// deck picker. It never creates a library or reads answers or review data.
public final class SpotlightSource {
    private let db: Database

    public struct Prompt: Sendable {
        public let id: String
        public let deck: String
        public let front: String
        public let category: String
        public let tags: [String]
    }

    public init(url: URL) throws {
        db = try Database(url: url, readOnly: true)
    }

    public func decks() throws -> [(id: String, name: String)] {
        try db.query(
            """
            SELECT id,json_extract(CAST(payload AS TEXT),'$.name') FROM objects
            WHERE kind='deck' AND deleted=0 ORDER BY sort DESC,id
            """
        ) { ($0.text(0), $0.text(1)) }
    }

    /// A deck rename also changes how its cards appear in search. Reading
    /// just revisions makes ordinary refreshes independent of prompt length.
    public func revisions() throws -> [String: String] {
        var snapshot = [String: String]()
        try db.each(
            """
            SELECT c.id,c.revision,d.revision
            FROM objects c JOIN objects d ON d.kind='deck' AND d.id=c.parent AND d.deleted=0
            WHERE c.kind='card' AND c.deleted=0
            """
        ) { row in
            snapshot[row.text(0)] = row.text(1) + ":" + row.text(2)
        }
        return snapshot
    }

    public func prompts(for ids: [String]) throws -> [Prompt] {
        guard !ids.isEmpty else { return [] }
        guard ids.count <= 250 else { throw LibraryError("Request up to 250 search results at once.") }
        let slots = Array(repeating: "?", count: ids.count).joined(separator: ",")
        return try db.query(
            """
            SELECT c.id,json_extract(CAST(d.payload AS TEXT),'$.name'),
                   substr(json_extract(CAST(c.payload AS TEXT),'$.front'),1,1024),
                   json_extract(CAST(c.payload AS TEXT),'$.category'),
                   json_extract(CAST(c.payload AS TEXT),'$.tags')
            FROM objects c JOIN objects d ON d.kind='deck' AND d.id=c.parent AND d.deleted=0
            WHERE c.kind='card' AND c.deleted=0 AND c.id IN (\(slots))
            """, ids.map(Value.text)
        ) { row in
            let tags = try row.decode(4, as: [String].self)
            return Prompt(
                id: row.text(0), deck: row.text(1), front: row.text(2), category: row.text(3),
                tags: tags.prefix(20).map { String($0.prefix(80)) })
        }
    }
}
