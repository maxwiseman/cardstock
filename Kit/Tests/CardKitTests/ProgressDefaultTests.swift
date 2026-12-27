import Foundation
import Testing

@testable import CardKit

@Test func progressStartsOnRecentActivityInTheSelectedScope() throws {
    let base = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let db = try Library(url: base.appending(path: "activity.sqlite"))
    let first = Deck(name: "Language")
    let second = Deck(name: "History")
    try db.save(first)
    try db.save(second)
    let hello = Flashcard(deckID: first.id, front: "Bonjour", back: "Hello")
    let city = Flashcard(deckID: second.id, front: "Capital of Italy", back: "Rome")
    try db.saveCards([hello, city])

    let now = Date.now
    #expect(try db.latestEvidence(now: now) == nil)
    try db.recordAnswer(hello, correct: true, at: now.addingTimeInterval(-180))
    #expect(try db.latestEvidence(now: now) == .quiz)
    try db.review(city.id, grade: .good, at: now.addingTimeInterval(-120))
    #expect(try db.latestEvidence(now: now) == .review)
    #expect(try db.latestEvidence(deckID: first.id, now: now) == .quiz)
    try db.recordAnswer(hello, correct: false, written: true, at: now.addingTimeInterval(-60))
    try db.recordAnswer(city, correct: true, at: now.addingTimeInterval(60))
    try db.recordAnswer(hello, correct: false, at: now.addingTimeInterval(-75))
    try db.recordAnswer(city, correct: true, at: now.addingTimeInterval(-10 * 86400))
    let quiz = try db.progress(evidence: .quiz, now: now)
    #expect(quiz.total.attempts == 2 && quiz.distinctCards == 1)
    #expect(try db.progress(days: 30, evidence: .quiz, now: now).distinctCards == 2)
    #expect(try db.progress(deckID: first.id, evidence: .review, now: now).distinctCards == 0)
    #expect(try db.progress(deckID: first.id, evidence: .written, now: now).distinctCards == 1)
    #expect(try db.latestEvidence(now: now) == .written)
    #expect(try db.latestEvidence(deckID: second.id, now: now) == .review)
    try db.deleteCard(hello.id)
    #expect(try db.latestEvidence(deckID: first.id, now: now) == nil)
    #expect(try db.latestEvidence(now: now) == .review)
    try db.deleteDeck(second.id)
    #expect(try db.latestEvidence(now: now) == nil)
}
