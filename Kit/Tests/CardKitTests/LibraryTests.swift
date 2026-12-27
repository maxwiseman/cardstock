import CloudKit
import Foundation
import Testing

@testable import CardKit

@Test func syncWaitsForAccountChangesButRetriesTemporaryFailures() {
    #expect(CloudAccountIssue(.available) == nil)
    #expect(CloudAccountIssue(.noAccount) == .signedOut)
    #expect(CloudAccountIssue(.restricted) == .restricted)
    #expect(CloudAccountIssue.signedOut.waitsForSignIn)
    #expect(CloudAccountIssue.restricted.waitsForSignIn)
    #expect(CloudAccountIssue.differentAccount.waitsForSignIn)
    #expect(CloudAccountIssue(.temporarilyUnavailable)?.waitsForSignIn == false)
    #expect(CloudAccountIssue(.couldNotDetermine)?.waitsForSignIn == false)
}

private func temporary(_ body: (Library) throws -> Void) throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try body(Library(url: dir.appending(path: "test.sqlite")))
}

@Test func unscheduledCardsAreReadyButNotDue() throws {
    try temporary { db in
        let deck = Deck(name: "Schedule")
        try db.save(deck)
        let fresh = Flashcard(deckID: deck.id, front: "New prompt", back: "Answer")
        let old = Flashcard(deckID: deck.id, front: "Previously studied", back: "Answer")
        try db.saveCards([fresh, old])
        #expect(try db.items(filter: .due).isEmpty)
        #expect(try !db.item(fresh.id).isDue)
        #expect(try db.item(fresh.id).isReady)
        #expect(try db.summaries().first?.due == 0)
        #expect(try db.summaries().first?.ready == 2)
        try db.review(old.id, grade: .again, at: .now.addingTimeInterval(-3600))
        #expect(try db.items(filter: .due).map(\.id) == [old.id])
        #expect(try db.items(filter: .unseen).map(\.id) == [fresh.id])
        #expect(try db.progress().due == 1)
        let session = try StudySession(library: db, mode: .review, deckID: deck.id)
        #expect(session.items.map(\.id) == [old.id, fresh.id])
    }
}

@Test(arguments: ["modern.apkg", "legacy.apkg", "full.colpkg"])
func realAnkiExports(_ filename: String) throws {
    try temporary { db in
        let path = try #require(Bundle.module.url(forResource: filename, withExtension: nil, subdirectory: "Fixtures"))
        let result = try db.importFile(path)
        #expect(result.count == 5)
        #expect(result.decks.map(\.name) == ["Test::Signals", "Test::Space"])
        #expect(result.warnings.isEmpty)
        let cards = try db.items().map(\.card)
        #expect(cards.contains { $0.front == "Joule" && $0.back == "Energy" })
        #expect(cards.contains { $0.front == "Energy" && $0.back == "Joule" })
        #expect(cards.contains { $0.front == "[planet] is hot." && $0.back.contains("Venus is hot.") })
        #expect(cards.contains { $0.front == "Venus is […]." })
        let original = try #require(cards.first { $0.front == "Energy" })
        #expect(try db.relatedCards(to: original).map(\.front) == ["Joule"])
        #expect(try !db.choices(for: original).contains("Energy"))
        let firstCloze = try #require(cards.first { $0.front == "[planet] is hot." })
        #expect(try db.relatedCards(to: firstCloze).map(\.front) == ["Venus is […]."])
        let card = try #require(cards.first { $0.front == "Ω & Ohms" })
        #expect(card.tags == ["science", "test"])
        #expect(card.back == "Resistance\nR")
        let image = try #require(card.backImage)
        #expect(try db.media(image)?.count == 68)
    }
}

@Test func importRoundTripAndRollback() throws {
    try temporary { db in
        let input = "Front,Back,Tags\r\n\"A, B\",\"two\nlines\",test\r\nC,\"he said \"\"hi\"\"\",wow"
        let deck = try #require(db.importText(input, name: "CSV").decks.first)
        let exported = try db.exportText(deckID: deck.id)
        let copy = try #require(db.importText(exported, name: "Copy").decks.first)
        let list = try db.items(deckID: copy.id).map(\.card)
        #expect(list.map(\.back) == ["two\nlines", "he said \"hi\""])
        #expect(list.map(\.tags) == [["test"], ["wow"]])
        #expect(throws: LibraryError.self) { try db.importText("a,b\n\"bad", name: "Broken") }
        #expect(try db.summaries().count == 2)
    }
}

@Test func sharedLibraryAndReview() throws {
    try temporary { db in
        let other = try Library(url: db.url)
        let before = try other.dataVersion()
        var deck = Deck(name: "Space", isBank: true)
        try db.save(deck)
        let card = Flashcard(deckID: deck.id, front: "Red planet?", back: "Mars", tags: ["astro"])
        try db.save(card)
        #expect(try other.dataVersion() != before)
        #expect(try other.items(search: "AstRo").first?.id == card.id)
        let first = try other.review(card.id, grade: .good)
        #expect(first.due > Date.now)
        #expect(try db.items(filter: .due).isEmpty)
        deck.algorithm = .halfLife
        try db.save(deck)
        let second = try db.review(card.id, grade: .easy)
        #expect(second.memory.reps == 2)
        #expect(second.correct == 2)
        #expect(try db.progress().total.attempts == 2)
        #expect(try db.summaries(banksOnly: true).first?.reviewed == 1)
        #expect(try other.items(random: true, excluding: [card.id]).isEmpty)
        try db.deleteDeck(deck.id)
        #expect(try other.items().isEmpty)
        #expect(try other.summaries().isEmpty)
    }
}

@Test func cloudMergeAndConcurrentChanges() throws {
    try temporary { a in
        try temporary { b in
            let deck = Deck(name: "Math")
            try a.save(deck)
            var card = Flashcard(deckID: deck.id, front: "1 + 1", back: "2")
            try a.save(card)
            let batch = try a.pending()
            for item in batch {
                try b.merge(item)
                try a.acknowledge(item)
            }
            try a.review(card.id, grade: .good)
            card.back = "Two"
            try b.save(card)
            for item in try a.pending() { try b.merge(item) }
            for item in try b.pending() { try a.merge(item) }
            #expect(try a.card(card.id).back == "Two")
            #expect(try b.schedule(card.id)?.correct == 1)
            try b.deleteCard(card.id)
            for old in batch {
                try b.acknowledge(old)
                try b.merge(old)
            }
            #expect(try b.pending().contains { $0.id == card.id && $0.deleted })
            #expect(try b.items().isEmpty)
        }
    }
}

@Test func syncCanReplaceAnEndedPlanAndAnErasedNote() throws {
    try temporary { a in
        try temporary { b in
            let deck = Deck(name: "Midterms")
            let card = Flashcard(deckID: deck.id, front: "Unit of energy", back: "Joule", category: "Units")
            try a.save(deck)
            try a.save(card)
            let plan = ExamPlan(deckID: deck.id, target: .now)
            try a.saveExam(plan)
            try a.saveNote("Original", for: card.id)
            for item in try a.pending() {
                try b.merge(item)
                try a.acknowledge(item)
            }
            try a.removeExam(in: deck.id)
            try a.saveNote("", for: card.id)
            let removals = try a.pending()
            for item in removals {
                try b.merge(item)
                try a.acknowledge(item)
            }
            #expect(try b.exam(in: deck.id) == nil)
            #expect(try b.note(for: card.id) == nil)
            let replacement = ExamPlan(deckID: deck.id, target: .now.addingTimeInterval(86400), categories: ["Units"])
            try b.saveExam(replacement)
            try b.saveNote("New semester", for: card.id)
            for item in removals { try b.merge(item) }
            for item in try b.pending() { try a.merge(item) }
            #expect(try a.exam(in: deck.id) == replacement)
            #expect(try a.note(for: card.id)?.body == "New semester")
        }
    }
}

@Test func scheduleTransitions() throws {
    for algorithm in Algorithm.allCases {
        var state = Schedule()
        var clock = Date.now
        for grade in [Grade.good, .good, .easy, .hard, .again, .good, .easy] {
            state = try state.next(grade, algorithm: algorithm, at: clock)
            #expect(state.due > clock)
            #expect(state.memory.stability > 0)
            clock = state.due
        }
        #expect(state.correct == 6)
        #expect(state.misses == 1)
    }
}

@Test func categoryBreakdownAndQuiz() throws {
    try temporary { db in
        let deck = Deck(name: "Unit 2")
        try db.save(deck)
        let words = Flashcard(deckID: deck.id, front: "Bicameral", back: "Two chambers", category: "Vocabulary")
        let date = Flashcard(deckID: deck.id, front: "First flight", back: "1903")
        let another = Flashcard(deckID: deck.id, front: "Moon landing", back: "1969")
        try db.saveCards([words, date, another])
        let now = Date()
        try db.review(words.id, grade: .easy, at: now.addingTimeInterval(-200))
        try db.review(date.id, grade: .again, at: now.addingTimeInterval(-100))
        try db.categorize([date.id, another.id], in: deck.id, as: "Key Dates")
        let report = try db.progress(deckID: deck.id, now: now)
        #expect(report.groups.map(\.name) == ["Key Dates", "Vocabulary"])
        #expect(report.groups.map(\.score.rate) == [0, 1])
        #expect(report.total.rate == 0.5)
        #expect(report.seen == 2)
        #expect(report.cards == 3)
        #expect(try db.categories(in: deck.id) == ["Key Dates", "Vocabulary"])
        let quiz = try StudySession(library: db, mode: .quiz, deckID: deck.id, category: "Key Dates")
        #expect(quiz.items.count == 2)
        let wrong = try #require(quiz.choices.first { $0 != quiz.current?.card.back })
        try quiz.answer(wrong)
        try quiz.answer(wrong)
        try quiz.advance()
        let correct = try #require(quiz.current?.card.back)
        try quiz.answer(correct)
        try quiz.advance()
        #expect(quiz.finished && quiz.missed.count == 1 && quiz.correct == 1)
        let quizReport = try db.progress(deckID: deck.id, evidence: .quiz)
        #expect(quizReport.total.attempts == 2)
        #expect(quizReport.total.rate == 0.5)
        #expect(try db.progress(deckID: deck.id).total.attempts == 2)
        #expect(try db.schedule(another.id) == nil)
        quiz.retryMissed()
        #expect(quiz.items.count == 1 && quiz.index == 0)
        let practice = try StudySession(library: db, mode: .practice, deckID: deck.id, category: "Vocabulary")
        #expect(practice.current?.card.id == words.id)
        practice.reveal()
        try practice.advance()
        #expect(try db.schedule(words.id)?.memory.reps == 1)
    }
}

@Test func examplesAreStableAcrossLaunches() throws {
    try temporary { db in
        try db.installExamplesIfEmpty()
        try db.installExamplesIfEmpty()
        let decks = try db.summaries()
        #expect(decks.count == 6)
        for row in decks {
            #expect(try db.categories(in: row.id).count >= 3)
        }
        try db.removeExamples()
        try db.installExamplesIfEmpty()
        #expect(try db.summaries().isEmpty)
    }
}

@Test func recentMissesUseLatestAttemptAndPeriod() throws {
    try temporary { db in
        let deck = Deck(name: "History")
        try db.save(deck)
        let a = Flashcard(deckID: deck.id, front: "a", back: "A", category: "Key Dates")
        let b = Flashcard(deckID: deck.id, front: "b", back: "B", category: "Key Dates")
        let c = Flashcard(deckID: deck.id, front: "c", back: "C", category: "Vocabulary")
        try db.saveCards([a, b, c])
        let now = Date()
        try db.review(a.id, grade: .again, at: now.addingTimeInterval(-300))
        try db.review(b.id, grade: .again, at: now.addingTimeInterval(-200))
        try db.review(a.id, grade: .good, at: now.addingTimeInterval(-100))
        try db.review(c.id, grade: .again, at: now.addingTimeInterval(-12 * 86400))
        let week = try db.progress(deckID: deck.id, days: 7, now: now)
        #expect(week.missedCardIDs == [b.id])
        #expect(week.total.missed == 2)
        #expect(try db.progress(days: 30, now: now).missedCardIDs == [b.id, c.id])
        #expect(try db.progress(evidence: .quiz, now: now).missedCardIDs.isEmpty)
        let queue = try StudySession(library: db, missedIn: week)
        #expect(queue.items.map(\.id) == [b.id])
        queue.reveal()
        try queue.advance()
        #expect(try db.progress(days: 7, now: now).total.attempts == 3)
        let unseen = try #require(week.groups.first { $0.name == "Vocabulary" })
        #expect(unseen.score.rate == nil)
    }
}

@Test func sessionsUseTheVisibleScope() throws {
    try temporary { db in
        let deck = Deck(name: "Unit 2")
        try db.save(deck)
        let a = Flashcard(deckID: deck.id, front: "Apollo 11", back: "1969", category: "Dates", starred: true)
        let b = Flashcard(deckID: deck.id, front: "Apollo 13", back: "1970", category: "Dates", starred: true)
        let c = Flashcard(deckID: deck.id, front: "Apollo 17", back: "1972", category: "Dates")
        let d = Flashcard(deckID: deck.id, front: "First flight", back: "1903", category: "Dates", starred: true)
        let e = Flashcard(
            deckID: deck.id, front: "Apollo 11 commander", back: "Armstrong", category: "People", starred: true)
        try db.saveCards([a, b, c, d, e])
        try db.review(b.id, grade: .easy)

        for mode in [StudyMode.review, .practice, .quiz] {
            let session = try StudySession(
                library: db, mode: mode, deckID: deck.id, filter: .starred,
                category: "Dates", search: "Apollo")
            #expect(Set(session.items.map(\.id)) == (mode == .review ? [a.id] : [a.id, b.id]))
        }
    }
}

@Test func categoriesTravelThroughTextFiles() throws {
    try temporary { db in
        let input = "Front,Back,Category,Tags\nMoon landing,1969,Key Dates,space\nOrbit,Path,Vocabulary,physics"
        let deck = try #require(db.importText(input, name: "History").decks.first)
        let file = try db.exportText(deckID: deck.id)
        let copy = try #require(db.importText(file, name: "Copy").decks.first)
        let rows = try db.items(deckID: copy.id, category: "Key Dates")
        #expect(rows.map(\.card.front) == ["Moon landing"])
        #expect(rows.first?.card.tags == ["space"])
        let literal = try #require(db.importText("#separator:tab\nfront\tback", name: "Literal").decks.first)
        #expect(try db.items(deckID: literal.id).first?.card.front == "front")
    }
}

@Test func quizChoicesPrioritizeWrittenThenLinkedThenSimilar() throws {
    try temporary { db in
        let deck = Deck(name: "Unit 1")
        try db.save(deck)
        var prompt = Flashcard(deckID: deck.id, front: "Moon landing", back: "1969", category: "Key Dates")
        prompt.distractors = ["1968"]
        let link = Flashcard(deckID: deck.id, front: "Sputnik", back: "1957", category: "Space")
        let other = Flashcard(deckID: deck.id, front: "First flight", back: "1903", category: "Key Dates")
        let noise = Flashcard(deckID: deck.id, front: "Planet", back: "Mars", category: "Key Dates")
        try db.saveCards([link, other, noise])
        try db.commit(prompt, related: [link.id, noise.id])
        #expect(try db.relatedCards(to: link).map(\.id) == [prompt.id])
        #expect(try Set(db.choices(for: prompt)) == Set(["1969", "1968", "1957", "1903"]))
        #expect(try db.choices(for: noise).isEmpty)
        try db.commit(noise, related: [])
        prompt.distractors = ["1964", "1967", "1971"]
        try db.save(prompt)
        #expect(try Set(db.choices(for: prompt)) == Set(["1969", "1964", "1967", "1971"]))
        try db.commit(link, related: [])
        #expect(try db.relatedCards(to: prompt).isEmpty)
        try db.commit(prompt, related: [link.id])
        try db.deleteCard(link.id)
        #expect(try db.relatedCards(to: prompt).isEmpty)
        prompt.distractors = ["1969 "]
        #expect(throws: LibraryError.self) { try db.save(prompt) }
        prompt.distractors = ["Mars", "  MARS "]
        #expect(throws: LibraryError.self) { try db.save(prompt) }
    }
}

@Test func linksSpaceSiblingsWithoutChangingMemory() throws {
    try temporary { db in
        let deck = Deck(name: "Unit 2")
        try db.save(deck)
        let rows = (0...5).map {
            Flashcard(
                deckID: deck.id, front: "Question \($0)", back: "Answer \($0)",
                created: Date(timeIntervalSince1970: Double($0)))
        }
        try db.saveCards(rows)
        try db.commit(rows[0], related: [rows[1].id])
        let session = try StudySession(library: db, mode: .review, deckID: deck.id)
        #expect(session.items.map(\.id) == [0, 2, 3, 4, 1, 5].map { rows[$0].id })
        #expect(try db.schedule(rows[1].id) == nil)
        let other = Deck(name: "Other")
        try db.save(other)
        let wrong = Flashcard(deckID: other.id, front: "Other", back: "Answer")
        try db.save(wrong)
        #expect(throws: LibraryError.self) { try db.commit(rows[0], related: [wrong.id]) }
        #expect(try db.relatedCards(to: rows[0]).map(\.id) == [rows[1].id])
    }
}
