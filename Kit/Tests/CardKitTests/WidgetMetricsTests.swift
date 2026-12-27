import Foundation
import Testing

@testable import CardKit

@Suite struct WidgetMetricsTests {
    @Test func dueSeparatesUnseenAndExpiredCards() throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try Library(url: dir.appending(path: "library.sqlite"))
        let deck = Deck(name: "Widget test")
        try library.save(deck)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let unseen = Flashcard(deckID: deck.id, front: "Unseen", back: "Never scheduled")
        try library.save(unseen)
        let card = Flashcard(deckID: deck.id, front: "Scheduled", back: "Yes")
        try library.save(card)
        try library.put(Schedule(now: now), kind: "schedule", id: card.id, parent: deck.id, date: now)
        for offset in [1, 400, 900, 901, 8 * 86_400] {
            let future = Flashcard(deckID: deck.id, front: "Upcoming", back: "Later")
            try library.save(future)
            let date = now.addingTimeInterval(Double(offset))
            try library.put(Schedule(now: date), kind: "schedule", id: future.id, parent: deck.id, date: date)
        }
        let before = try Library.widgetMetrics(at: library.url, now: now)
        #expect(before.due == 1)
        #expect(before.future.map(\.count) == [3, 1])
        #expect(before.future.map { $0.date.timeIntervalSince(now) } == [900, 1800])
        try library.deleteCard(card.id)
        #expect(try Library.widgetMetrics(at: library.url, now: now).due == 0)
        try library.deleteDeck(deck.id)
        #expect(try Library.widgetMetrics(at: library.url, now: now).future.isEmpty)
    }

    @Test func reviewWeekMatchesProgressAcrossDST() throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try Library(url: dir.appending(path: "library.sqlite"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 11, hour: 16)))
        let deck = Deck(name: "Widget test")
        try library.save(deck)
        for offset in -7...0 {
            let card = Flashcard(deckID: deck.id, front: "Question", back: "Answer")
            try library.save(card)
            let time = try #require(calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)))
            try library.review(card.id, grade: offset.isMultiple(of: 2) ? .easy : .again, at: time)
            try library.recordAnswer(card, correct: false, at: time)
        }
        let week = try Library.widgetMetrics(at: library.url, now: now, calendar: calendar)
        let report = try library.progress(now: now, calendar: calendar)
        #expect(week.days.map(\.score) == report.days.map(\.score))
        #expect(week.days.map(\.date) == report.days.map(\.date))
        #expect(week.days.map(\.score.attempts) == Array(repeating: 1, count: 7))
        #expect(week.days.map(\.score.correct) == [1, 0, 1, 0, 1, 0, 1])
        #expect(week.due == report.due)
        #expect(calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: week.expires).day == 7)
    }
}
