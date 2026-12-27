import Foundation

extension Library {
    /// Stable keys and original timestamps avoid duplicate samples on another device.
    public func installExamplesIfEmpty() throws {
        guard try metadata("sampleCategories") == nil else {
            try upgradeDesignQuiz()
            return
        }
        try db.transaction {
            guard try metadata("sampleCategories") == nil else { return }
            try setMetadata("sampleCategories", Data([1]))
            let upgrading = try metadata("examples") != nil
            if !upgrading {
                try setMetadata("examples", Data([1]))
                guard try db.query("SELECT 1 FROM objects LIMIT 1", [], { $0.int(0) }).isEmpty else { return }
            }
            for index in Self.examples.indices {
                let deck = Self.exampleDeck(index)
                if !upgrading {
                    try put(deck, kind: "deck", id: deck.id, date: deck.created, flag: deck.isBank, stamp: deck.created)
                } else if index == Self.designIndex {
                    guard try isOriginal(deck, kind: "deck", id: deck.id, created: deck.created) else { continue }
                }
                for i in Self.examples[index].3.indices {
                    var card = Self.exampleCard(deck, index, i)
                    if upgrading && index == Self.designIndex {
                        // Very early samples predate categories. Never turn a
                        // user's cleared category into a fresh factory stamp.
                        var legacy = card
                        legacy.category = nil
                        guard try isOriginal(legacy, kind: "card", id: card.id, parent: deck.id, created: card.created)
                        else { continue }
                    } else if upgrading {
                        guard let previous: Flashcard = try read("card", card.id),
                            previous.front == card.front, previous.back == card.back, previous.category == nil
                        else { continue }
                        let category = card.category
                        card = previous
                        card.category = category
                    }
                    if index == Self.designIndex {
                        try storeDesignQuiz(card, at: i)
                    } else {
                        try store(card, stamp: deck.created.addingTimeInterval(Double(i) / 100 + 1))
                    }
                }
            }
        }
    }

    public func removeExamples() throws {
        for deck in try summaries() where deck.id.hasPrefix("example-") { try deleteDeck(deck.id) }
    }

    private static let designIndex = 1

    private static func exampleDeck(_ index: Int) -> Deck {
        let (name, theme, bank, _) = examples[index]
        let date = Date(timeIntervalSince1970: 1_735_689_600 - Double(index))
        var deck = Deck(id: "example-\(index)", name: name, theme: theme, isBank: bank, created: date)
        if index == 2 {
            deck.frontLanguage = "fr-FR"
            deck.backLanguage = "en-US"
        }
        return deck
    }

    private static func exampleCard(_ deck: Deck, _ index: Int, _ i: Int) -> Flashcard {
        let pair = examples[index].3[i]
        return Flashcard(
            id: "\(deck.id)-\(i)", deckID: deck.id, front: pair.0, back: pair.1,
            category: groupNames[index][assignments[index][i]],
            created: deck.created.addingTimeInterval(Double(i) / 100))
    }

    /// Exact factory stamps also protect an edit that restores the original
    /// words. Compare the complete JSON object to preserve unknown fields.
    private func isOriginal<T: Encodable>(
        _ original: T, kind: String, id: String, parent: String = "", created: Date, offset: Double = 0
    ) throws -> Bool {
        let data = try db.query(
            """
            SELECT payload FROM objects WHERE kind=? AND id=? AND parent=? AND deleted=0 AND flag=0
            AND sort=? AND stamp=?
            """,
            [
                .text(kind), .text(id), .text(parent), .real(created.timeIntervalSince1970),
                .real(created.addingTimeInterval(offset).timeIntervalSince1970),
            ]
        ) { $0.data(0) }.first
        guard let data, let actual = try? JSONSerialization.jsonObject(with: data) as? NSDictionary,
            let expected = try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any]
        else { return false }
        return actual.isEqual(to: expected)
    }

    private func upgradeDesignQuiz() throws {
        let deck = Self.exampleDeck(Self.designIndex)
        let start = deck.created.timeIntervalSince1970
        // Avoid a write transaction on normal launches. An old factory card
        // can also arrive via sync after first launch, so check its own stamp.
        let eligible = try db.query(
            """
            SELECT 1 FROM objects c JOIN objects d ON d.kind='deck' AND d.id=c.parent AND d.deleted=0
            WHERE c.kind='card' AND c.deleted=0 AND c.parent=? AND d.stamp=?
            AND c.sort>=? AND c.sort<? AND c.stamp=c.sort+1 LIMIT 1
            """, [.text(deck.id), .real(start), .real(start), .real(start + 1)]
        ) { $0.int(0) }
        guard !eligible.isEmpty else { return }
        try db.transaction {
            guard try isOriginal(deck, kind: "deck", id: deck.id, created: deck.created) else { return }
            for index in Self.designQuiz.indices {
                let card = Self.exampleCard(deck, Self.designIndex, index)
                guard try isOriginal(card, kind: "card", id: card.id, parent: deck.id, created: card.created, offset: 1)
                else { continue }
                try storeDesignQuiz(card, at: index)
            }
        }
    }

    private func storeDesignQuiz(_ original: Flashcard, at index: Int) throws {
        let quiz = Self.designQuiz[index]
        var card = original
        card.answerExplanation = quiz.correct
        card.distractors = quiz.alternatives.map(\.0)
        card.distractorExplanations = Dictionary(uniqueKeysWithValues: quiz.alternatives)
        try store(card, stamp: card.created.addingTimeInterval(2))
    }

    private static let designQuiz: [(correct: String, alternatives: [(String, String)])] = [
        (
            "The opening inside a mug’s handle is negative space. Its shape helps you recognize the handle.",
            [
                (
                    "The area occupied by the main forms in a composition.",
                    "The subjects occupy positive space. Trace the gaps along their edges to find negative space."
                ),
                (
                    "The parts of a composition with the darkest tonal values.",
                    "Tone describes lightness. A white gap and a black gap can both be negative space."
                ),
                (
                    "The depth suggested by overlapping objects in a composition.",
                    "Overlap suggests which object is nearer. Negative space describes the shapes left between objects."
                ),
            ]
        ),
        (
            "The sloping sides of A and V can leave a distracting gap. Moving just those two letters closer is kerning.",
            [
                (
                    "Adjusting the spacing across a whole run of letters.",
                    "That’s tracking. Kerning lets you fix one awkward pair without changing the rest of the word."
                ),
                (
                    "Adjusting the width of the spaces between words.",
                    "Word spacing changes the gap at a word break. Kerning can close the gap between T and o in “To”."
                ),
                (
                    "Adjusting the spacing between two lines of type.",
                    "Leading separates lines vertically. Kerning changes how two letters sit side by side."
                ),
            ]
        ),
        (
            "With 14-point leading, three lines span 28 points from the first baseline to the third. Count the two intervals.",
            [
                (
                    "The visible gap between the ink on successive lines.",
                    "A long descender can narrow the visible gap even when the baselines stay fixed."
                ),
                (
                    "The height of a capital letter above the baseline.",
                    "That’s cap height. Leading measures the distance from one line’s baseline to the next."
                ),
                (
                    "The spacing applied across all the letters in a line.",
                    "Tracking spaces letters horizontally. Leading controls the vertical rhythm of lines."
                ),
            ]
        ),
        (
            "A poster might lead your eye from a headline to a date and then a venue. Size, weight and contrast guide that sequence.",
            [
                (
                    "The distribution of visual weight across a composition.",
                    "Balance describes where weight sits. A balanced layout can still have a clear first focal point."
                ),
                (
                    "The arrangement of elements along shared edges or centers.",
                    "Alignment creates visual connections. Hierarchy indicates which element should stand out first."
                ),
                (
                    "The grouping of related elements by placing them close together.",
                    "Proximity shows which items belong together. Hierarchy can make one item more prominent within a group."
                ),
            ]
        ),
        (
            "Draw a straight line through the center of a color wheel. Its two ends identify a complementary pair.",
            [
                (
                    "Two hues next to each other on a color wheel.",
                    "Neighboring hues are analogous. Complements sit half a turn apart."
                ),
                (
                    "Two hues a third of a turn apart on a color wheel.",
                    "A third of a turn is 120°, the spacing in a triad. Complementary hues are 180° apart."
                ),
                (
                    "Two colors of the same hue with different lightness.",
                    "These are monochromatic variations. Changing lightness alone keeps the hue in the same position on the wheel."
                ),
            ]
        ),
        (
            "Two fonts set at 12 points can look different in size. The one with the taller lowercase x often looks larger.",
            [
                (
                    "The height of a flat capital letter such as H.",
                    "That’s cap height. The x-height measures the main body of lowercase letters."
                ),
                (
                    "The distance from the baseline to the top of a lowercase h.",
                    "The stem of h rises beyond the x-height. Its top marks the ascender height."
                ),
                (
                    "The distance from the baseline to the bottom of a lowercase p.",
                    "That measures descender depth. A lowercase x rests on the baseline and extends upward."
                ),
            ]
        ),
        (
            "A headline can span three columns while a photo spans two. Shared guides keep their edges aligned.",
            [
                (
                    "The empty space between two adjacent columns of a layout.",
                    "That gap is a gutter, one part of a grid. The grid defines the columns too."
                ),
                (
                    "The blank border between a page’s edge and its content.",
                    "That border is a margin. A grid can divide the usable area inside it."
                ),
                (
                    "The arrangement of text and images in a finished layout.",
                    "The layout is the result. Several different layouts can follow the same grid."
                ),
            ]
        ),
    ]

    private static let groupNames = [
        ["Distances", "Stars", "Solar system"],
        ["Composition", "Typography", "Color"],
        ["Greetings", "Daily life", "Travel"],
        ["Equations", "Components", "Units"],
        ["Asia", "Europe", "Africa", "Americas", "Oceania"],
        ["Rules", "Derivatives", "Integrals"],
    ]
    private static let assignments = [
        [0, 1, 2, 0, 1, 2, 1, 1, 1, 2], [0, 1, 1, 0, 2, 1, 0], [0, 0, 1, 1, 2, 1, 0, 2, 2, 2, 0, 1],
        [0, 2, 1, 0, 0, 1, 0, 1, 2], [0, 1, 2, 3, 3, 0, 0, 1, 4, 1, 2, 3, 0, 2, 1], [0, 0, 1, 1, 1, 2, 1, 2],
    ]

    private static let examples: [(String, Theme, Bool, [(String, String)])] = [
        (
            "Astronomy", .iris, false,
            [
                (
                    "What is a light-year?",
                    "The distance light travels in a vacuum in one year, about 9.46 trillion kilometers."
                ),
                (
                    "Why do stars twinkle?",
                    "Turbulence in Earth’s atmosphere bends starlight by constantly changing amounts."
                ),
                ("Which planet has the shortest day?", "Jupiter. One rotation takes just under ten hours."),
                (
                    "What is an astronomical unit?",
                    "Exactly 149,597,870,700 meters, roughly the average distance between Earth and the Sun."
                ),
                ("What powers the Sun?", "Nuclear fusion of hydrogen into helium."),
                (
                    "What causes the seasons?",
                    "The tilt of Earth’s axis changes sunlight angle and day length over the year."
                ),
                ("Which galaxy is home to the Sun?", "The Milky Way."),
                ("What is a pulsar?", "A rotating neutron star whose beams of radiation sweep across Earth."),
                ("What is the event horizon?", "The boundary beyond which even light cannot escape a black hole."),
                (
                    "Why is the Moon’s near side always facing Earth?",
                    "Tidal locking. Its rotation and orbital periods match."
                ),
            ]
        ),
        (
            "Principles of Design", .citrus, false,
            [
                ("What is negative space?", "The unoccupied area around and between the subjects of a composition."),
                ("What is kerning?", "Adjusting the space between a particular pair of letters."),
                ("What is leading?", "The vertical distance between successive baselines of type."),
                ("What is visual hierarchy?", "The order in which a composition directs attention to its elements."),
                ("What is a complementary color pair?", "Two hues opposite one another on a color wheel."),
                ("What is a typeface’s x-height?", "The height of a lowercase x, measured from the baseline."),
                ("What is a grid?", "A system of horizontal and vertical guides used to align elements."),
            ]
        ),
        (
            "French Essentials", .mint, false,
            [
                ("À bientôt", "See you soon"), ("Enchanté", "Nice to meet you"), ("Peut-être", "Maybe"),
                ("Il pleut", "It’s raining"), ("Je voudrais…", "I would like…"), ("Tout à fait", "Absolutely"),
                ("À demain", "See you tomorrow"), ("Où est la gare ?", "Where is the train station?"),
                ("S’il vous plaît", "Please"), ("Combien ça coûte ?", "How much does it cost?"),
                ("De rien", "You’re welcome"), ("J’ai faim", "I’m hungry"),
            ]
        ),
        (
            "Circuit Theory", .sky, true,
            [
                ("State Ohm’s law.", "V = IR. Voltage equals current times resistance."),
                ("What is the unit of capacitance?", "The farad (F)."),
                ("What does an inductor oppose?", "A change in current."),
                ("What is the time constant of an RC circuit?", "τ = RC, in seconds."),
                ("What is Kirchhoff’s current law?", "The algebraic sum of all currents at a node is zero."),
                ("How do series resistances combine?", "Add them. R = R₁ + R₂ + …"),
                ("What is electrical power in a DC circuit?", "P = VI, measured in watts."),
                ("What does an ideal capacitor do at DC steady state?", "It acts as an open circuit."),
                ("What is the reciprocal of resistance?", "Conductance, measured in siemens."),
            ]
        ),
        (
            "World Capitals", .rose, true,
            [
                ("Capital of Japan?", "Tokyo"), ("Capital of Iceland?", "Reykjavík"),
                ("Capital of Kenya?", "Nairobi"), ("Capital of Peru?", "Lima"),
                ("Capital of Canada?", "Ottawa"), ("Capital of Mongolia?", "Ulaanbaatar"),
                ("Capital of Vietnam?", "Hanoi"), ("Capital of Portugal?", "Lisbon"),
                ("Capital of New Zealand?", "Wellington"), ("Capital of Finland?", "Helsinki"),
                ("Capital of Ghana?", "Accra"), ("Capital of Argentina?", "Buenos Aires"),
                ("Capital of Nepal?", "Kathmandu"), ("Capital of Morocco?", "Rabat"),
                ("Capital of Norway?", "Oslo"),
            ]
        ),
        (
            "Calculus", .sand, false,
            [
                ("The chain rule", "d/dx f(g(x)) = f′(g(x)) · g′(x)"),
                ("The product rule", "(fg)′ = f′g + fg′"),
                ("Derivative of sin x", "cos x"), ("Derivative of cos x", "−sin x"),
                ("Derivative of ln x", "1/x for x > 0"), ("Antiderivative of 1/x", "ln |x| + C"),
                ("Derivative of eˣ", "eˣ"), ("Antiderivative of x²", "x³/3 + C"),
            ]
        ),
    ]
}
