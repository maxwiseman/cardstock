import Foundation

/// One connected component of live, explicitly linked cards. A large component
/// opens around the chosen card, with the same bound as a practice session.
public struct KnowledgeMap: Sendable {
    public struct Node: Identifiable, Sendable {
        public let id: String
        public let prompt: String
        public let category: String?
        public let recall: Double?
        /// Unassisted accuracy across this card's most recent ten graded
        /// attempts. This remains separate from the scheduler's forecast.
        public let mastery: Double?
    }

    public let nodes: [Node]
    public let links: [String: Set<String>]
    public let isPartial: Bool
    public let focus: Node

    public var studyIDs: [String] { nodes.map(\.id) }

    public func neighbors(of id: String) -> [Node] {
        let adjacent = links[id] ?? []
        return nodes.filter { adjacent.contains($0.id) }.sorted {
            $0.prompt.localizedStandardCompare($1.prompt) == .orderedAscending
        }
    }
}

extension Library {
    /// Traverse both sides of each undirected link. UNION deduplicates cycles.
    /// Check the far endpoint before adding it to the queue so a dangling or
    /// cross-deck record can't connect otherwise unrelated components.
    /// Unary + removes the ID column's TEXT affinity (the JSON expression
    /// has none). SQLite can then seek the endpoint index on each hop.
    private static func traverse(_ from: String, _ to: String, recursive: Bool = true) -> String {
        """
        SELECT other.id FROM \(recursive ? "component CROSS JOIN" : "") objects e INDEXED BY linked_\(from)
        JOIN objects other ON other.kind='card' AND other.deleted=0 AND other.parent=?1
            AND other.id=json_extract(CAST(e.payload AS TEXT),'$.\(to)')
        WHERE e.kind='link' AND e.deleted=0 AND e.flag=1 AND e.parent=?1
            AND json_extract(CAST(e.payload AS TEXT),'$.\(from)')=+\(recursive ? "component.id" : "c.id")
            AND other.id<>\(recursive ? "component.id" : "c.id")
        """
    }

    public func knowledgeMap(
        in deckID: String, centeredOn requested: String? = nil, at date: Date = .now
    ) throws -> KnowledgeMap? {
        let deck = try self.deck(deckID)
        let seed: String?
        if let requested {
            seed = requested
        } else {
            seed = try db.query(
                """
                SELECT a.id FROM objects e
                JOIN objects a ON a.kind='card' AND a.deleted=0 AND a.parent=e.parent
                    AND a.id=json_extract(CAST(e.payload AS TEXT),'$.a')
                JOIN objects b ON b.kind='card' AND b.deleted=0 AND b.parent=e.parent
                    AND b.id=json_extract(CAST(e.payload AS TEXT),'$.b')
                WHERE e.kind='link' AND e.deleted=0 AND e.flag=1 AND e.parent=? AND a.id<>b.id
                ORDER BY e.sort DESC, e.id DESC LIMIT 1
                """, [.text(deckID)]
            ) { $0.text(0) }.first
        }
        guard let seed else { return nil }
        let result = try db.query(
            """
            WITH RECURSIVE component(id) AS (
                SELECT id FROM objects WHERE kind='card' AND deleted=0 AND parent=?1 AND id=?2
                UNION \(Self.traverse("a", "b"))
                UNION \(Self.traverse("b", "a"))
                LIMIT 51
            )
            SELECT c.id,substr(json_extract(CAST(c.payload AS TEXT),'$.front'),1,360),
                   json_extract(CAST(c.payload AS TEXT),'$.category'),s.payload,
                   (SELECT avg(earned) FROM (
                       SELECT e.flag AND coalesce(json_extract(CAST(e.payload AS TEXT),'$.context.hints'),0)=0 AS earned
                       FROM objects e INDEXED BY attempts_by_card
                       WHERE e.kind IN ('review','written','quiz') AND e.deleted=0 AND e.parent=?1
                           AND json_extract(CAST(e.payload AS TEXT),'$.cardID')=+c.id AND e.sort<=?3
                       ORDER BY e.sort DESC,e.id DESC LIMIT 10
                   ))
            FROM component CROSS JOIN objects c
            LEFT JOIN objects s ON s.kind='schedule' AND s.deleted=0 AND s.id=c.id
            WHERE c.kind='card' AND c.id=component.id
            """, [.text(deckID), .text(seed), .real(date.timeIntervalSince1970)]
        ) { row in
            let schedule = row.isNull(3) ? nil : try row.decode(3, as: Schedule.self)
            let prompt = row.text(1)
            return KnowledgeMap.Node(
                id: row.text(0), prompt: prompt.isEmpty ? "Media card" : prompt,
                category: row.isNull(2) ? nil : row.text(2),
                recall: schedule?.predictedRecall(algorithm: deck.algorithm, at: date),
                mastery: row.isNull(4) ? nil : row.real(4))
        }
        guard result.count > 1 else { return nil }
        let nodes = Array(result.prefix(50))
        let ids = nodes.map(\.id)
        let slots = Array(repeating: "?", count: ids.count).joined(separator: ",")
        var links = [String: Set<String>]()
        try db.each(
            """
            SELECT payload FROM objects INDEXED BY linked_a
            WHERE kind='link' AND deleted=0 AND flag=1 AND parent=?
            AND json_extract(CAST(payload AS TEXT),'$.a') IN (\(slots))
            AND json_extract(CAST(payload AS TEXT),'$.b') IN (\(slots))
            """, [.text(deckID)] + ids.map(Value.text) + ids.map(Value.text)
        ) { row in
            let link: CardLink = try row.decode(0)
            guard link.a != link.b else { return }
            links[link.a, default: []].insert(link.b)
            links[link.b, default: []].insert(link.a)
        }
        // The most connected prompt is a useful entry point for a new map.
        // A specific request always takes precedence over that default.
        let hub = nodes.max { (links[$0.id]?.count ?? 0) < (links[$1.id]?.count ?? 0) }
        guard let focus = nodes.first(where: { $0.id == requested }) ?? hub,
            links[focus.id] != nil
        else { return nil }
        return KnowledgeMap(nodes: nodes, links: links, isPartial: result.count > nodes.count, focus: focus)
    }

    /// The picker can jump into any cluster, including cards beyond the first
    /// 50 of a dense graph. It never fetches the deck's answers or attachments.
    public func linkedPrompts(
        in deckID: String, matching search: String = "", limit: Int = 30, offset: Int = 0
    ) throws -> [KnowledgeMap.Node] {
        _ = try deck(deckID)
        let query = search.clean
        let filter = query.isEmpty ? "" : "AND \(CardSearch.promptMatch)"
        let args: [Value] = [.text(deckID)] + (query.isEmpty ? [] : [.text(query)])
        return try db.query(
            """
            SELECT c.id,substr(json_extract(CAST(c.payload AS TEXT),'$.front'),1,360),
                   json_extract(CAST(c.payload AS TEXT),'$.category')
            FROM objects c WHERE c.kind='card' AND c.deleted=0 AND c.parent=?
            \(filter) AND EXISTS (
                \(Self.traverse("a", "b", recursive: false))
                UNION ALL \(Self.traverse("b", "a", recursive: false))
            )
            ORDER BY c.sort,c.id LIMIT ? OFFSET ?
            """, args + [.int(min(51, max(0, limit))), .int(max(0, offset))], cancellable: !query.isEmpty
        ) { row in
            let prompt = row.text(1)
            return KnowledgeMap.Node(
                id: row.text(0), prompt: prompt.isEmpty ? "Media card" : prompt,
                category: row.isNull(2) ? nil : row.text(2), recall: nil, mastery: nil)
        }
    }
}
