import Foundation

/// Aggregate-only widget feed. No card text, IDs, media or deck names cross
/// the app group boundary. Future counts let the widget advance offline.
public struct WidgetMetrics: Sendable {
    public let due: Int
    public let future: [(date: Date, count: Int)]
    public let days: [DayResult]
    public let expires: Date
}

extension Library {
    /// Open a dedicated read-only connection off the main thread. Both queries
    /// run in the same WAL snapshot, without contending for the writer lock.
    public static func widgetMetrics(
        at url: URL, now: Date = .now, calendar: Calendar = .current
    ) throws -> WidgetMetrics {
        let today = calendar.startOfDay(for: now)
        let boundaries = (-6...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        guard boundaries.count == 7, let expires = calendar.date(byAdding: .day, value: 7, to: today) else {
            throw LibraryError("Couldn’t calculate local dates for the widget.")
        }
        let db = try Database(url: url, readOnly: true)
        try db.run("BEGIN")
        defer { try? db.run("ROLLBACK") }

        // The first bucket counts cards due now. Future schedules are grouped
        // into quarter hours, rounded up so a card is never advertised early.
        var due = 0
        var future = [(date: Date, count: Int)]()
        try db.each(
            """
            SELECT CASE WHEN s.sort <= ? THEN 0
                        ELSE CAST(s.sort/900 AS INTEGER) + (s.sort > CAST(s.sort/900 AS INTEGER) * 900)
                   END AS bucket, count(*)
            FROM objects s
            JOIN objects c ON c.kind='card' AND c.deleted=0 AND c.id=s.id AND c.parent=s.parent
            JOIN objects d ON d.kind='deck' AND d.deleted=0 AND d.id=c.parent
            WHERE s.kind='schedule' AND s.deleted=0 AND s.sort<?
            GROUP BY bucket ORDER BY bucket
            """, [.real(now.timeIntervalSince1970), .real(expires.timeIntervalSince1970)]
        ) { row in
            if row.int(0) == 0 {
                due = row.int(1)
            } else {
                future.append((Date(timeIntervalSince1970: row.real(0) * 900), row.int(1)))
            }
        }

        // Group by actual calendar boundaries rather than assuming a local
        // day always contains 86,400 seconds at a daylight-saving transition.
        var days = boundaries.map { DayResult(date: $0) }
        let clauses = (0..<6).map { "WHEN e.sort < ? THEN \($0)" }.joined(separator: " ")
        var arguments = boundaries.dropFirst().map { Value.real($0.timeIntervalSince1970) }
        arguments += [.real(boundaries[0].timeIntervalSince1970), .real(now.timeIntervalSince1970)]
        try db.each(
            """
            SELECT CASE \(clauses) ELSE 6 END AS day, count(*), sum(e.flag)
            FROM objects e
            JOIN objects c ON c.kind='card' AND c.deleted=0
                AND c.id=json_extract(CAST(e.payload AS TEXT),'$.cardID')
            JOIN objects d ON d.kind='deck' AND d.deleted=0 AND d.id=c.parent
            WHERE e.kind='review' AND e.deleted=0 AND e.sort BETWEEN ? AND ?
            GROUP BY day
            """, arguments
        ) { row in
            let day = row.int(0)
            days[day].score.attempts = row.int(1)
            days[day].score.correct = row.int(2)
        }
        return WidgetMetrics(due: due, future: future, days: days, expires: expires)
    }
}
