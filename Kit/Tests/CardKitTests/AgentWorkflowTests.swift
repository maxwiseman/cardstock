import Foundation
import Testing

@testable import CardKit

@Suite struct AgentWorkflowTests {
    private func temporary(_ body: (Library, Deck) throws -> Void) throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try Library(url: folder.appending(path: "Agent.sqlite"))
        let deck = Deck(name: "Mechanics")
        try db.save(deck)
        try body(db, deck)
    }

    @Test func sourcedNotesAndCloze() throws {
        let section = try SourceDrafts(
            deckID: "class", source: "Lecture 5, slide 8",
            text:
                "# Vocabulary\n- Mass: amount of matter\n• Force — push or pull\nWhat is the SI unit of force? Newton\nThis is a paragraph.\nMass: amount of matter"
        )
        #expect(section.cards.map(\.front) == ["Mass", "Force", "What is the SI unit of force?"])
        #expect(section.cards.map(\.back) == ["amount of matter", "push or pull", "Newton"])
        #expect(section.cards.allSatisfy { $0.category == "Vocabulary" && $0.source == "Lecture 5, slide 8" })
        #expect(section.skippedLines == 1)
        let paragraph = try SourceDrafts(
            deckID: "class", source: "Chemistry p. 30", text: "An ion in solution is still an ion.",
            blankTerms: ["ion"])
        #expect(paragraph.cards.first?.front == "An […] in solution is still an […].")
        #expect(paragraph.cards.first?.back == "ion")
        #expect(throws: LibraryError.self) { try SourceDrafts(deckID: "class", source: " ", text: "A: B") }
        #expect(throws: LibraryError.self) {
            try SourceDrafts(
                deckID: "class", source: "Note",
                text: (0..<26).map { "Q\($0): A" }.joined(separator: "\n"))
        }
    }

    @Test func proposalPreviewAndStaleAtomicRollback() throws {
        try temporary { db, deck in
            let original = Flashcard(deckID: deck.id, front: "Momentum", back: "Mass times velocity")
            try db.save(original)
            try db.review(original.id, grade: .good)
            var edit = try db.editDraft(for: original.id, in: deck.id)
            edit.card.source = " p. 24 "
            edit.card.hints = [" Look at units "]
            let insert = AgentDraft(
                new: Flashcard(deckID: deck.id, front: "What is impulse?", back: "Change in momentum"))
            let plan = try db.propose([insert, edit], in: deck.id)
            #expect(plan.changes.last?.card.source == "p. 24")
            #expect(try db.summaries().first?.total == 1)
            #expect(try db.card(original.id).source == nil)
            let other = try Library(url: db.url)
            var concurrent = original
            concurrent.back = "Mass multiplied by velocity"
            try other.save(concurrent)
            #expect(throws: LibraryError.self) { try db.apply(plan) }
            #expect(try db.summaries().first?.total == 1)
            #expect(try db.card(original.id).back == concurrent.back)
            var fresh = try db.editDraft(for: original.id, in: deck.id)
            fresh.card.hints = [" Look at units "]
            let next = try db.propose([insert, fresh], in: deck.id)
            try db.apply(next)
            #expect(try db.summaries().first?.total == 2)
            #expect(try db.card(original.id).hints == ["Look at units"])
            #expect(try db.schedule(original.id)?.correct == 1)
            #expect(throws: LibraryError.self) { try db.apply(next) }
            #expect(throws: LibraryError.self) { try db.propose([insert, insert], in: deck.id) }
        }
    }

    @Test func specializedEditsAreProtectedAndAssistanceAffectsScores() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try Library(url: folder.appending(path: "Study.sqlite"))
        let deck = Deck(name: "Practice")
        try library.save(deck)
        var card = Flashcard(deckID: deck.id, front: "What is 2 plus 2?", back: "4")
        card.hints = ["Add two pairs"]
        card.formula = FormulaDefinition(
            prompt: "What is {{x}} plus {{x}}?", expression: "x+x",
            variables: [.init(name: "x", minimum: 2, maximum: 5)])
        try library.save(card)
        var edit = try library.editDraft(for: card.id, in: deck.id)
        edit.card.front = "Text-only replacement"
        #expect(throws: LibraryError.self) { try library.propose([edit], in: deck.id) }
        edit.card.front = card.front
        edit.card.source = "Mathematics worksheet"
        try library.apply(library.propose([edit], in: deck.id))
        #expect(try library.card(card.id).formula == card.formula)
        let draw = try library.formulaDraw(for: library.card(card.id))
        let check = try await library.checkAnswer(
            draw.problem.answer, to: card.id, confidence: .unsure, hintsUsed: 1, draw: draw)
        #expect(check.assisted)
        #expect(check.verdict == .correct)
        try library.recordAnswer(check, correct: true)
        let event = try #require(library.history(of: card.id).first)
        #expect(!event.correct)
        #expect(event.context?.confidence == .unsure)
        #expect(event.context?.hints == 1)
    }

    @Test func formulaDrawsUseDeliveredValuesAndRejectStaleRevisions() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try Library(url: folder.appending(path: "Formula.sqlite"))
        let deck = Deck(name: "Practice")
        try library.save(deck)
        var card = Flashcard(deckID: deck.id, front: "Editor example", back: "999 m/s")
        card.formula = FormulaDefinition(
            prompt: "Double {{x}} m/s.", expression: "2*x",
            variables: [.init(name: "x", minimum: 5, maximum: 5)], unit: "m/s",
            tolerancePercent: 1, absoluteTolerance: 0.3)
        let other = Flashcard(deckID: deck.id, front: "Unrelated", back: "10.31 m/s")
        try library.saveCards([card, other])
        let draw = try library.formulaDraw(for: library.card(card.id))
        #expect(draw.problem.answer == "10 m/s")
        try library.validate(draw, for: library.card(card.id))
        #expect(throws: LibraryError.self) { try library.validate(draw, for: library.card(other.id)) }
        await #expect(throws: LibraryError.self) {
            try await library.checkAnswer("999 m/s", to: card.id, allowModel: false)
        }
        await #expect(throws: LibraryError.self) {
            try await library.checkAnswer("10 m/s", to: other.id, allowModel: false, draw: draw)
        }
        let equivalent = try await library.checkAnswer("36 km/h", to: card.id, draw: draw)
        #expect(equivalent.verdict == .correct)
        let approximate = try await library.checkAnswer("10.2 m/s", to: card.id, draw: draw)
        #expect(approximate.verdict == .correct)
        let outside = try await library.checkAnswer("10.31 m/s", to: card.id, draw: draw)
        #expect(outside.verdict == .missed)
        try library.recordAnswer(outside, correct: false)
        let event = try #require(library.history(of: card.id).first)
        #expect(event.context?.mistakenFor == nil)
        try library.save(card)  // Same values, new revision.
        #expect(throws: LibraryError.self) { try library.validate(draw, for: library.card(card.id)) }
        #expect(throws: LibraryError.self) { try library.recordAnswer(equivalent, correct: true) }
        await #expect(throws: LibraryError.self) {
            try await library.checkAnswer("10 m/s", to: card.id, draw: draw)
        }
        #expect(try library.history(of: card.id).count == 1)
    }

    @Test func auditAndGuideUseDeckScopeAndPreserveData() throws {
        try temporary { db, deck in
            let other = Deck(name: "Elsewhere")
            try db.save(other)
            let cards = [
                Flashcard(deckID: deck.id, front: "Kinetic energy", back: "Energy associated with motion"),
                Flashcard(deckID: deck.id, front: "  kinetic  energy  ", back: "ENERGY associated with motion"),
                Flashcard(deckID: deck.id, front: "Kinetic energy", back: "Stored energy"),
                Flashcard(deckID: deck.id, front: "What is it?", back: "What is it?"),
                Flashcard(deckID: deck.id, front: "Force", back: "A push or pull", tags: ["interaction"]),
                Flashcard(deckID: other.id, front: "Oscillations", back: "Periodic motion"),
            ]
            try db.saveCards(cards)
            let audit = try db.audit(in: deck.id, limit: 2)
            #expect(audit.scanned == 5)
            #expect(audit.counts[.duplicate] == 1)
            #expect(audit.counts[.conflictingAnswers] == 1)
            #expect(audit.counts[.genericPrompt] == 1)
            #expect(audit.counts[.sameSides] == 1)
            #expect(audit.page.count == 2)
            #expect(try db.audit(in: deck.id, limit: 2, offset: 2).page.count == 2)
            let report = try db.coverage(
                of: ["kinetic energy", "interaction force", "force of gravity", "oscillations"], in: deck.id)
            #expect(report.map(\.status) == [.matched, .matched, .partial, .missing])
            #expect(report.map(\.matchingCards) == [3, 1, 0, 0])
            #expect(report[2].missingTerms == ["gravity"])
            #expect(try db.items(deckID: deck.id).count == 5)
        }
    }

    @Test func answerCheckIsPrivateAndDoesNotSchedule() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try Library(url: folder.appending(path: "Learner.sqlite"))
        let deck = Deck(name: "Geography")
        try db.save(deck)
        var france = Flashcard(deckID: deck.id, front: "Capital of France?", back: "Paris")
        let italy = Flashcard(deckID: deck.id, front: "Capital of Italy?", back: "Rome")
        try db.saveCards([france, italy])
        let first = try await db.checkAnswer("Rome", to: france.id, multipleChoice: true)
        #expect(first.verdict == .missed)
        #expect(try db.history(of: france.id).isEmpty)
        try db.recordAnswer(first, correct: false)
        #expect(try db.history(of: france.id).first?.context?.mistakenFor == italy.id)
        let answer = try await db.checkAnswer("Paris", to: france.id, allowModel: false)
        #expect(answer.verdict == .correct)
        try db.recordAnswer(answer, correct: true)
        #expect(try db.progress(deckID: deck.id, evidence: .quiz).total.missed == 1)
        #expect(try db.progress(deckID: deck.id, evidence: .written).total.correct == 1)
        #expect(try db.schedule(france.id) == nil)
        let stale = try await db.checkAnswer("private guessed answer", to: france.id, allowModel: false)
        #expect(stale.verdict == .selfCheck)
        try db.recordAnswer(stale, correct: false)
        let payloads = try db.db.query("SELECT payload FROM objects WHERE kind IN ('written','quiz')") { $0.text(0) }
        #expect(payloads.count == 3)
        #expect(
            payloads.allSatisfy {
                !$0.contains("private guessed answer") && !$0.contains("Paris") && !$0.contains("Rome")
            })
        france.front = "New prompt"
        try db.save(france)
        #expect(throws: LibraryError.self) { try db.recordAnswer(stale, correct: false) }
    }
}
