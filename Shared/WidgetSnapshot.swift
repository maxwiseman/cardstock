import Foundation

/// The app and extension share only aggregate counts. The extension has no
/// reason to open the library or know any card or deck identifiers.
nonisolated struct WidgetSnapshot: Codable, Equatable, Sendable {
    static let kind = "Cardstock.Review"
    static let reviewURL = URL(string: "cardstock://review")

    struct Day: Codable, Equatable, Sendable {
        let date: Date
        let attempts: Int
        let correct: Int
    }

    struct Increase: Codable, Equatable, Sendable {
        let date: Date
        let count: Int
    }

    struct Display: Sendable {
        let due: Int
        let days: [Day]

        var today: Int { days.last?.attempts ?? 0 }
        var weeklyAttempts: Int { days.reduce(0) { $0 + $1.attempts } }
        var recall: Double? {
            let total = weeklyAttempts
            return total == 0 ? nil : Double(days.reduce(0) { $0 + $1.correct }) / Double(total)
        }
    }

    let due: Int
    let future: [Increase]
    let days: [Day]
    let expires: Date

    static var location: URL? {
        GroupContainer.url?
            .appending(path: "ReviewWidget-v1.json")
    }

    static func read(from url: URL) -> Self? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func display(at date: Date, calendar: Calendar = .current) -> Display? {
        guard date < expires, days.count == 7, let last = days.last,
            calendar.startOfDay(for: last.date) == last.date, date >= last.date
        else { return nil }

        // Retire old days and insert empty ones even when Cardstock isn't open.
        var week = days
        while let previous = week.last, let next = calendar.date(byAdding: .day, value: 1, to: previous.date),
            next <= date
        {
            week.removeFirst()
            week.append(Day(date: next, attempts: 0, correct: 0))
        }
        let added = future.prefix { $0.date <= date }.reduce(0) { $0 + $1.count }
        return Display(due: due + added, days: week)
    }

    /// Emit entries for schedule changes and midnight, capped to avoid an
    /// oversized timeline for libraries with thousands of scheduled cards.
    func dates(after now: Date, calendar: Calendar = .current) -> [Date] {
        guard now < expires else { return [] }
        var dates = Set(future.lazy.map(\.date).filter { now < $0 && $0 < expires })
        let today = calendar.startOfDay(for: now)
        for delta in 1...7 {
            if let day = calendar.date(byAdding: .day, value: delta, to: today), day < expires {
                dates.insert(day)
            }
        }
        dates.insert(expires)
        return Array(dates.sorted().prefix(48))
    }
}
