import Foundation
import Testing

@testable import CardKit

struct FormulaPracticeTests {
    private func example(
        _ value: Double = 2, _ expression: String = "x", unit: String = "",
        percent: Double = 0, absolute: Double = 0
    ) -> FormulaDefinition {
        FormulaDefinition(
            prompt: "Use {{x}}.", expression: expression,
            variables: [.init(name: "x", minimum: value, maximum: value)],
            unit: unit, tolerancePercent: percent, absoluteTolerance: absolute)
    }

    @Test func operationsRespectPrecedenceAndDomain() throws {
        let cases: [(String, Double)] = [
            ("x^3^2", 512), ("-x^2", -4), ("(-x)^2", 4), ("x^-2", 0.25),
            ("x * (3 - 1) / .5", 8), ("x - -3", 5), ("0.5 × x · 3 ÷ 2", 1.5),
            ("x * 2E-3", 0.004), ("sqrt(abs(-8 * x))", 4), ("x * sin(pi / 2)", 2),
            ("cos(0) * x", 2), ("x * ln(e)", 2), ("log10(100) + x", 4),
        ]
        for (expression, expected) in cases {
            let problem = try example(2, expression).generate()
            #expect(abs(problem.value - expected) < 1e-12)
            #expect(problem.accepts(problem.answer))
        }
    }

    @Test func templatingUsesDisplayedValuesAndOnlyValidDraws() throws {
        let template = FormulaDefinition(
            prompt: #"For \(v={{v}}\) and \(m={{m}}\), calculate \(m/v\). Repeat {{v}}."#,
            expression: "m/v",
            variables: [
                .init(name: "v", minimum: -1, maximum: 1, step: 0.5),
                .init(name: "m", minimum: 0.1, maximum: 0.3, step: 0.1),
            ])
        try template.validate()
        for _ in 0..<50 {
            let p = try template.generate()
            let match = try #require(p.question.firstMatch(of: /v=([0-9.-]+).*m=([0-9.]+)/))
            let v = try #require(Double(match.1))
            let m = try #require(Double(match.2))
            #expect([-1, -0.5, 0.5, 1].contains(v))
            #expect([0.1, 0.2, 0.3].contains(m))
            #expect(p.value == m / v)
            #expect(p.question.hasSuffix("Repeat \(match.1)."))
            #expect(!p.question.contains("{{"))
            #expect(p.accepts(p.answer))
        }
    }

    @Test func validationFindsAValidInteriorValue() throws {
        let formula = FormulaDefinition(
            prompt: "Evaluate at {{x}}.", expression: "sqrt(x - 3) + sqrt(3 - x)",
            variables: [.init(name: "x", minimum: 0, maximum: 4)])
        try formula.validate()
        let result = try formula.generate()
        #expect(result.question == "Evaluate at 3.")
        #expect(result.accepts("0"))
    }

    @Test func equivalentUnitsAndDimensions() throws {
        let checks: [(Double, String, String, String)] = [
            (500, "m", "0.5 km", "500 m²"), (1, "hr", "60 minutes", "60 seconds"),
            (1, "kg", "1e3g", "1000 mg"), (10, "m/s", "36 km/h", "10 m s"),
            (10, "m/s²", "10 m s⁻²", "10 m/s"), (1, "J", "1 kg·m²/s²", "1 N"),
            (3, "N", "3 kg*m/s^2", "3 kg m/s"), (1, "kWh", "3600000 joules", "1 kW"),
            (100, "cm²", "0.01 m^2", "100 centimeters"), (1, "L", "1000 cm3", "1000 m³"),
            (230, "V", "0.23 kV", "0.23 mV"), (1, "Ω", "1 V/A", "1 A/V"),
            (1, "g/mL", "1000 kg/m³", "1 g/L"), (1, "mA", "1000 µA", "1000 MA"),
            (1, "W", "1 J/s", "1 J*s"), (1, "ft", "12 inches", "12 in/"),
            (180, "°", "3.141592653589793 rad", "180 rad"),
        ]
        for (value, unit, yes, no) in checks {
            let problem = try example(value, unit: unit).generate()
            #expect(problem.accepts(yes), "Expected \(yes) to equal \(problem.answer)")
            #expect(!problem.accepts(no), "Unexpectedly accepted \(no) for \(problem.answer)")
            #expect(!problem.accepts(String(value)))
        }
    }

    @Test func gridCrossingZeroSkipsUndefinedValues() throws {
        let template = FormulaDefinition(
            prompt: "Period for {{f}} Hz", expression: "1/f",
            variables: [.init(name: "f", minimum: -0.3, maximum: 0.3, step: 0.1)], unit: "s")
        for _ in 0..<40 {
            let problem = try template.generate()
            #expect(abs(problem.value) <= 10)
            #expect(problem.accepts(problem.answer))
        }
    }

    @Test func tolerancesAreAppliedAfterConversion() throws {
        let p = try example(-2, unit: "kg", percent: 1).generate()
        #expect(p.accepts("−2020 g"))
        #expect(p.accepts("-1.98kg"))
        #expect(!p.accepts("-2020.1 g"))
        #expect(!p.accepts("2 kg"))
        let nearZero = try example(0, unit: "m", percent: 5, absolute: 0.01).generate()
        #expect(nearZero.accepts("-1 cm"))
        #expect(!nearZero.accepts("1.001 cm"))
        let custom = try example(123.456, unit: "widgets").generate()
        #expect(custom.accepts("123.456 widgets"))
        #expect(!custom.accepts("123.456 widget"))
        let bare = try example(1, "x/3").generate()
        #expect(bare.accepts(bare.answer))
        #expect(!bare.accepts("0.3333"))
        for text in [
            "", "NaN", "Infinity", "1e309", "1/3", "0.33333333333333 kg", "0.33333333333333 and 99",
            String(repeating: " ", count: 130) + bare.answer,
        ] {
            #expect(!bare.accepts(text))
        }
    }

    @Test func invalidCalculationsAndRanges() {
        for expression in [
            "", "2", "x+", "(x", "x)", "x(x)", "2x", "x/0", "x + y", "log10(-x)", "sqrt(-x)",
            "log(x)", "x ^ 100000", "x * 1e500", "x + 2 2", "x,3", "x=5", "run('x')",
            String(repeating: "-", count: 30) + "x", String(repeating: "x+", count: 300),
        ] {
            #expect(throws: LibraryError.self) { try example(2, expression).validate() }
        }
        var invalid = [FormulaDefinition]()
        func edit(_ mutate: (inout FormulaDefinition) -> Void) {
            var f = example()
            mutate(&f)
            invalid.append(f)
        }
        edit { $0.prompt = "{{x}} and {{y}}" }
        edit { $0.prompt = "missing" }
        edit { $0.variables = [] }
        edit { $0.variables[0].step = 0 }
        edit { $0.variables[0].step = .nan }
        edit { $0.variables[0].minimum = 3 }
        edit { $0.variables[0].maximum = .infinity }
        edit { $0.variables[0].maximum = 1e10 }
        edit { $0.variables[0].name = "1st" }
        edit { $0.variables.append($0.variables[0]) }
        edit { $0.tolerancePercent = -1 }
        edit { $0.absoluteTolerance = .infinity }
        for formula in invalid {
            #expect(throws: LibraryError.self) { try formula.validate() }
        }
    }

    @Test func formulaCardPersistsAndGradesTheGeneratedQuestion() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try Library(url: folder.appending(path: "Formulas.sqlite"))
        let deck = Deck(name: "Mechanics", icon: .formula)
        try library.save(deck)
        var card = Flashcard(deckID: deck.id, front: "Original sample", back: "Old example", category: "Mechanics")
        card.formula = example(10, "x*2", unit: "m/s")
        try library.save(card)
        #expect(try library.card(card.id) == card)
        #expect(try library.insights(in: deck.id).formulas == [card.id])
        let session = try StudySession(library: library, mode: .quiz, deckID: deck.id)
        #expect(session.mode == .write)
        #expect(session.solution == "20 m/s")
        await session.check("72 km/h", allowModel: false)
        #expect(session.assessment?.outcome == .correct)
        try session.advance(grade: .good)
        #expect(try library.progress(deckID: deck.id, evidence: .written).total.correct == 1)
        #expect(try library.card(card.id) == card)
        card.formula?.expression = "x / 0"
        #expect(throws: LibraryError.self) { try library.save(card) }
    }
}
