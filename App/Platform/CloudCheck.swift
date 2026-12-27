#if DEBUG && CLOUDKIT
    import CardKit
    import CloudKit
    import Foundation

    /// An explicit development diagnostic. It never reads the production library.
    /// Only the newly generated test zone is removed at the end.
    enum CloudCheck {
        static func run() async throws {
            let testID = "Check-" + UUID().uuidString
            let folder = URL.temporaryDirectory.appending(path: testID)
            defer { try? FileManager.default.removeItem(at: folder) }
            guard let bundle = Bundle.main.bundleIdentifier else { throw LibraryError("Missing identifier.") }
            let container = "iCloud." + bundle
            let first = try Library(url: folder.appending(path: "A.sqlite"))
            let second = try Library(url: folder.appending(path: "B.sqlite"))
            let a = try CloudSync(url: first.url, identifier: container, zoneName: testID)
            let b = try CloudSync(url: second.url, identifier: container, zoneName: testID)
            let cloud = CKContainer(identifier: container).privateCloudDatabase
            let zoneID = CKRecordZone.ID(zoneName: testID, ownerName: CKCurrentUserDefaultName)
            var deck = Deck(name: "Sync verification", theme: .mint, icon: .book, isBank: true)
            deck.frontLanguage = "fr-FR"
            deck.backLanguage = "en-US"
            try first.save(deck)
            var card = Flashcard(deckID: deck.id, front: "Test question", back: "Test answer", category: "Dates")
            card.distractors = ["Earlier", "Later"]
            card.answerExplanation = "The reference confirms this answer."
            card.distractorExplanations = ["Earlier": "That event came before the one in question."]
            card.hints = ["A first clue", "A second clue"]
            card.source = "Lecture 4, slide 2"
            let related = Flashcard(deckID: deck.id, front: "Related", back: "A different answer", category: "Other")
            try first.save(related)
            guard
                let media = Data(
                    base64Encoded:
                        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="),
                let mask = OcclusionMask(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
            else { throw LibraryError("The test diagram couldn’t be created.") }
            try first.commit(card, images: [true: media], audio: [:], related: [related.id])
            let diagram = try first.createDiagram(
                in: deck.id, image: DiagramImage(data: media),
                labels: [DiagramLabel(mask: mask, answer: "Label")], category: "Diagrams")
            let formula = FormulaDefinition(
                prompt: "Double {{v}} m/s.", expression: "2*v",
                variables: [FormulaVariable(name: "v", minimum: 1, maximum: 10)], unit: "m/s")
            var math = Flashcard(deckID: deck.id, front: "Double 1 m/s.", back: "2 m/s", category: "Formulas")
            math.formula = formula
            try first.save(math)
            let exam = ExamPlan(deckID: deck.id, target: .now.addingTimeInterval(86400), categories: ["Dates"])
            try first.saveExam(exam)
            try first.saveNote("Check the date.", for: card.id)
            let example = try formula.generate()
            try first.saveNote("Check units.", for: math.id, example: example)
            do {
                try await a.sync()
                try await b.sync()
                let cover = try second.deck(deck.id)
                guard cover.theme == .mint, cover.coverIcon == .book,
                    cover.frontLanguage == "fr-FR", cover.backLanguage == "en-US"
                else { throw LibraryError("Cover or language choices failed to sync.") }
                let received = try second.card(card.id)
                guard let image = received.frontImage, try second.media(image) == media, received.category == "Dates"
                else {
                    throw LibraryError("Media or category didn’t round-trip.")
                }
                guard try second.relatedCards(to: received).map(\.id) == [related.id],
                    received.distractors == card.distractors, received.hints == card.hints,
                    received.source == card.source, received.answerExplanation == card.answerExplanation,
                    received.distractorExplanations == card.distractorExplanations
                else { throw LibraryError("Links, hints, source or quiz answers failed to sync.") }
                guard let hidden = diagram.first, try second.card(hidden.id) == hidden,
                    try second.card(math.id).formula == formula, try second.exam(in: deck.id) == exam,
                    try second.note(for: card.id)?.body == "Check the date.",
                    try second.note(for: math.id)?.example == example
                else { throw LibraryError("Diagram, formula, plan or note failed to sync.") }
                try second.review(card.id, grade: .easy)
                let quiz = try StudySession(library: second, mode: .quiz, deckID: deck.id, category: "Dates")
                quiz.rateConfidence(.certain)
                quiz.hint()
                try quiz.answer("Earlier")
                try quiz.advance()
                let writing = try StudySession(library: second, mode: .write, deckID: deck.id, category: "Dates")
                await writing.check("Test answer")
                guard writing.assessment?.outcome == .correct else { throw LibraryError("Written answer failed.") }
                try writing.advance(grade: .good)
                var edited = try first.card(card.id)
                edited.front = "Edited offline"
                try first.save(edited)
                try await b.sync()
                try await a.sync()
                try await b.sync()
                guard try first.schedule(card.id)?.correct == 1, try first.progress(deckID: deck.id).total.correct == 1,
                    try first.progress(deckID: deck.id, evidence: .quiz).total.missed == 1,
                    try first.progress(deckID: deck.id, evidence: .written).total.correct == 1,
                    try second.card(card.id).front == edited.front,
                    try second.card(card.id).explanation(forAnswer: "Earlier")
                        == edited.distractorExplanations?["Earlier"]
                else {
                    throw LibraryError("Concurrent edits or study progress didn’t round-trip.")
                }
                let event = try first.history(of: card.id).first { $0.evidence == .quiz }
                guard event?.context?.confidence == .certain, event?.context?.hints == 1,
                    try first.insights(in: deck.id).plan?.earned == 1
                else { throw LibraryError("Confidence, hints or exam progress didn’t sync.") }
                try second.removeExam(in: deck.id)
                try second.saveNote("", for: card.id)
                try await b.sync()
                try await a.sync()
                guard try first.exam(in: deck.id) == nil, try first.note(for: card.id) == nil
                else { throw LibraryError("Removal of a plan or note didn’t sync.") }
                let replacement = ExamPlan(
                    deckID: deck.id, target: .now.addingTimeInterval(172800), categories: ["Formulas"])
                try first.saveExam(replacement)
                try first.saveNote("New note", for: card.id)
                try await a.sync()
                try await b.sync()
                guard try second.exam(in: deck.id) == replacement, try second.note(for: card.id)?.body == "New note"
                else { throw LibraryError("Replacement plan or note didn’t sync.") }
                try second.deleteDeck(deck.id)
                try await b.sync()
                try await a.sync()
                guard try first.summaries().isEmpty, try first.items().isEmpty else {
                    throw LibraryError("Deletion didn’t sync.")
                }
            } catch {
                _ = try? await cloud.deleteRecordZone(withID: zoneID)
                throw error
            }
            _ = try await cloud.deleteRecordZone(withID: zoneID)
        }
    }
#endif
