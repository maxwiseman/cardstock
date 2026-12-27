#if DEBUG
    import Foundation
    import CardKit

    /// Opt-in, temporary UI fixture. Neither this library nor its generated history
    /// can reach the normal database or CloudKit.
    enum DemoLibrary {
        static func make() throws -> Library {
            let path = URL.temporaryDirectory.appending(path: "CardstockDemo-\(UUID().uuidString).sqlite")
            let library = try Library(url: path)
            let deck = Deck(id: "demo-history", name: "World History · Unit 2", theme: .iris)
            try library.save(deck)
            let groups = [
                (
                    "Vocabulary",
                    [
                        ("Sovereignty", "Supreme authority over a territory"),
                        ("Colony", "A territory governed by another state"),
                        ("Republic", "A state governed through representatives"),
                        ("Treaty", "A formal agreement between states"),
                        ("Monarchy", "Government with a monarch as head of state"),
                    ]
                ),
                (
                    "Key Dates",
                    [
                        ("Fall of Constantinople", "1453"), ("French Revolution begins", "1789"),
                        ("Congress of Vienna concludes", "1815"), ("End of World War I", "1918"),
                    ]
                ),
                (
                    "People",
                    [
                        ("First emperor of Rome", "Augustus"), ("First emperor of a unified China", "Qin Shi Huang"),
                        ("Founder of the Mongol Empire", "Genghis Khan"),
                        ("Author of The Prince", "Niccolò Machiavelli"),
                    ]
                ),
                (
                    "Places",
                    [
                        ("Capital of the Aztec Empire", "Tenochtitlan"), ("Capital of the Inca Empire", "Cusco"),
                        ("City divided by a wall in 1961", "Berlin"),
                    ]
                ),
            ]
            var cards: [Flashcard] = []
            for (category, pairs) in groups {
                for pair in pairs {
                    cards.append(Flashcard(deckID: deck.id, front: pair.0, back: pair.1, category: category))
                }
            }
            let vocabulary = [
                (
                    "A sovereign state can make and enforce its own laws.",
                    "Sovereignty describes who has final authority."
                ),
                (
                    "Another state controls the territory’s government.",
                    "A colony is a territory under another state’s control."
                ),
                (
                    "Citizens choose representatives to govern on their behalf.",
                    "That describes a representative republic."
                ),
                (
                    "A treaty records commitments made by the states that sign it.",
                    "A treaty is an agreement between states."
                ),
                (
                    "The head of state holds a royal title, such as king or queen.",
                    "That describes a monarchy, where a monarch heads the state."
                ),
            ]
            for index in vocabulary.indices {
                let others = vocabulary.indices.filter { $0 != index }
                cards[index].answerExplanation = vocabulary[index].0
                let alternatives = others.map { cards[$0].back }
                cards[index].distractors = alternatives
                cards[index].distractorExplanations = Dictionary(
                    uniqueKeysWithValues: zip(alternatives, others.map { vocabulary[$0].1 }))
            }
            cards[0].hints = ["Think about borders and authority.", "A state answers to no higher authority."]
            cards[0].source = "Unit 2 · Chapter 3, page 42"
            try library.saveCards(cards)
            try library.commit(cards[0], related: Set(cards[1...4].map(\.id)))
            try library.commit(cards[6], related: [cards[5].id, cards[7].id])
            try library.saveNote("The congress followed the Napoleonic Wars.", for: cards[7].id)
            for _ in 0..<2 {
                let quiz = try StudySession(
                    library: library, mode: .quiz, deckID: deck.id, ids: [cards[6].id, cards[7].id], comparePair: true)
                quiz.rateConfidence(.certain)
                try quiz.answer(cards[7].back)
            }
            var counter = 0
            for (day, count) in [8, 13, 6, 16, 11, 18, 10].enumerated() {
                let date = Calendar.current.date(byAdding: .day, value: day - 6, to: .now) ?? .now
                for n in 0..<count {
                    let index = (counter * 7) % cards.count
                    let miss =
                        [5, 6, 8].contains(index)
                        ? counter % 3 != 0 : (index > 8 ? counter % 4 == 0 : counter % 13 == 0)
                    try library.review(
                        cards[index].id, grade: miss ? .again : .good,
                        at: date.addingTimeInterval(Double(n + 1 - count)))
                    counter += 1
                }
            }
            return library
        }
    }
#endif
