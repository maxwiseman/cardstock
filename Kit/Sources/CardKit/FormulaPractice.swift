import Foundation

public struct FormulaVariable: Codable, Hashable, Sendable {
    public var name: String
    public var minimum: Double
    public var maximum: Double
    public var step: Double

    public init(name: String, minimum: Double, maximum: Double, step: Double = 1) {
        self.name = name
        self.minimum = minimum
        self.maximum = maximum
        self.step = step
    }
}

public struct FormulaDefinition: Codable, Hashable, Sendable {
    public var prompt: String
    public var expression: String
    public var variables: [FormulaVariable]
    public var unit: String
    public var tolerancePercent: Double
    public var absoluteTolerance: Double

    public init(
        prompt: String, expression: String, variables: [FormulaVariable], unit: String = "",
        tolerancePercent: Double = 1, absoluteTolerance: Double = 0
    ) {
        self.prompt = prompt
        self.expression = expression
        self.variables = variables
        self.unit = unit
        self.tolerancePercent = tolerancePercent
        self.absoluteTolerance = absoluteTolerance
    }

    /// Verify a definition without depending on a particular random draw.
    public func validate() throws {
        _ = try makeProblem(randomize: false)
    }

    public func generate() throws -> FormulaProblem {
        try makeProblem(randomize: true)
    }

    private func makeProblem(randomize: Bool) throws -> FormulaProblem {
        guard !prompt.clean.isEmpty, prompt.utf8.count <= 3000 else {
            throw LibraryError("Write a short question containing your variables.")
        }
        guard (1...320).contains(expression.count), expression.utf8.count <= 1024 else {
            throw LibraryError("Write a calculation of up to 320 characters.")
        }
        guard (1...8).contains(variables.count) else { throw LibraryError("Use one to eight variables.") }
        guard unit.utf8.count <= 48, unit == unit.clean, !unit.contains(where: \.isNewline) else {
            throw LibraryError("Enter a short unit symbol such as m/s, or leave it blank.")
        }
        guard (0...100).contains(tolerancePercent), absoluteTolerance.isFinite, absoluteTolerance >= 0 else {
            throw LibraryError("Use 0–100% tolerance and a nonnegative absolute margin.")
        }
        var counts = [Int]()
        var names = Set<String>()
        for variable in variables {
            let name = variable.name
            guard name.wholeMatch(of: /[A-Za-z][A-Za-z0-9_]{0,19}/) != nil,
                !["pi", "e"].contains(name), names.insert(name).inserted
            else {
                throw LibraryError(
                    "Give each variable a unique name starting with a letter. Names pi and e are constants.")
            }
            guard prompt.contains("{{\(name)}}") else { throw LibraryError("Add {{\(name)}} to the question.") }
            let intervals = (variable.maximum - variable.minimum) / variable.step
            guard variable.minimum.isFinite, variable.maximum.isFinite, variable.maximum >= variable.minimum,
                variable.step.isFinite, variable.step > 0, (0...1_000_000).contains(intervals)
            else {
                throw LibraryError("Check \(name)’s range. Use a positive step and at most one million steps.")
            }
            let count = Int((intervals + 4 * intervals.ulp).rounded(.down))
            if variable.maximum > variable.minimum
                && (count == 0 || variable.minimum + variable.step == variable.minimum)
            {
                throw LibraryError("Use a step that fits inside \(name)’s range.")
            }
            counts.append(count)
        }
        for match in prompt.matches(of: /\{\{([A-Za-z][A-Za-z0-9_]*)\}\}/) {
            if !names.contains(String(match.1)) { throw LibraryError("Add a range for \(match.1).") }
        }

        // Some legal ranges cross singularities, e.g. division by a velocity
        // of zero. Skip those combinations. The fixed probes are shared with
        // validation so a previously validated template always has a fallback.
        let randomTries = randomize ? 12 : 0
        // Enumerate every combination on small grids. For larger grids
        // sample the diagonal plus each variable independently at both ends.
        let combinations = counts.reduce(1) { min(33, $0 * ($1 + 1)) }
        let probes = combinations <= 32 ? combinations : 9 + 2 * counts.count
        for attempt in -randomTries..<probes {
            var cursor = attempt
            var values = [String: Double]()
            var displayed = [String: String]()
            for (index, variable) in variables.enumerated() {
                let steps = counts[index]
                let draw: Int
                switch attempt {
                case ..<0: draw = Int.random(in: 0...steps)
                case _ where combinations <= 32:
                    draw = cursor % (steps + 1)
                    cursor /= steps + 1
                case 0...8: draw = steps * attempt / 8
                default:
                    let singledOut = index == (attempt - 9) / 2
                    draw = singledOut == attempt.isMultiple(of: 2) ? steps : 0
                }
                let raw = variable.minimum.addingProduct(Double(draw), variable.step)
                // A decimal grid that crosses zero must include zero. In
                // binary, -0.3 + 3 × 0.1 can leave a tiny nonzero divisor.
                let rounding = max(variable.minimum.ulp, (Double(draw) * variable.step).ulp)
                let token = formulaNumber(draw > 0 && abs(raw) <= rounding ? 0 : raw)
                // Grade from the numbers the learner sees, never from hidden precision.
                values[variable.name] = Double(token) ?? raw
                displayed[variable.name] = token
            }
            do {
                var parser = Arithmetic(expression, variables: values)
                let result = try parser.evaluate()
                if let unused = variables.first(where: { !parser.used.contains($0.name) }) {
                    throw LibraryError("Use \(unused.name) in the calculation or remove it from the question.")
                }
                let margin = max(absoluteTolerance, abs(result) * (tolerancePercent / 100))
                let inputs = variables.map { "\($0.name) = \(displayed[$0.name] ?? "")" }.joined(separator: ", ")
                var question = prompt.clean
                for (name, token) in displayed {
                    question = question.replacingOccurrences(of: "{{\(name)}}", with: token)
                }
                let expected = unit.isEmpty ? "" : " \(unit)"
                if !unit.isEmpty {
                    let alternative = FormulaUnit.parse(unit) == nil ? "" : " or equivalent units"
                    question += "\nGive your answer in \(unit)\(alternative)."
                }
                let compact = formulaNumber(result, compact: true)
                let rounded = Double(compact) ?? result
                let display = abs(rounded - result) <= margin ? compact : formulaNumber(result)
                let answer = "\(display)\(expected)"
                let relation = Double(display) == result ? "=" : "≈"
                let explanation = "\(inputs)\n\(expression) \(relation) \(answer)"
                return FormulaProblem(
                    question: question, answer: answer, explanation: explanation,
                    value: result, unit: unit, tolerance: margin)
            } catch is UndefinedCalculation {
                continue
            }
        }
        throw LibraryError("No valid result. Check for division by zero, invalid roots or logarithms, and overflow.")
    }
}

private func formulaNumber(_ number: Double, compact: Bool = false) -> String {
    if number == 0 { return "0" }
    return String(format: compact ? "%.6g" : "%.14g", locale: Locale(identifier: "en_US_POSIX"), number)
}

public struct FormulaProblem: Sendable, Hashable, Codable {
    public let question: String
    public let answer: String
    public let explanation: String
    public let value: Double
    public let unit: String
    /// Maximum allowed error in the question's requested units.
    public let tolerance: Double

    /// Check the text that will actually appear in the quiz. Rounding a
    /// candidate can put it back inside the accepted interval.
    func quizChoices() -> [String] {
        let suffix = unit.isEmpty ? "" : " \(unit)"
        guard value.isFinite, tolerance.isFinite, tolerance >= 0, answer.hasSuffix(suffix),
            let shown = Double(answer.dropLast(suffix.count)), shown.isFinite, accepts(answer)
        else { return [] }
        let compact = formulaNumber(value, compact: true) + suffix == answer
        let whole = shown.rounded() == shown && !(shown == 0 && tolerance > 0 && tolerance < 1)
        let step = max(tolerance, abs(shown) / 10, whole ? 1 : shown.ulp * 16)
        var options = [answer]
        var seen: Set<Double> = [shown]
        let offsets = [-5.0, -4, -3, -2, -1.25, 1.25, 2, 3, 4, 5].shuffled() + [-1.05, 1.05, -1.01, 1.01]
        var candidates = offsets.map { shown.addingProduct($0, step) }
        // Prefer plausible same-sign answers, retaining a fallback for large tolerances.
        if shown != 0 { candidates.sort { $0.sign == shown.sign && $1.sign != shown.sign } }
        for candidate in candidates {
            guard candidate.isFinite else { continue }
            let number = formulaNumber(whole ? candidate.rounded() : candidate, compact: compact)
            let option = number + suffix
            guard let parsed = Double(number), parsed.isFinite, seen.insert(parsed).inserted,
                !accepts(option)
            else { continue }
            options.append(option)
            if options.count == 4 { break }
        }
        return options.count > 1 ? options.shuffled() : []
    }

    public func accepts(_ text: String) -> Bool {
        guard text.utf8.count <= 128 else { return false }
        let input = text.clean.replacingOccurrences(of: "−", with: "-")
        guard let match = input.wholeMatch(of: /([+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[Ee][+-]?[0-9]+)?)(.*)/),
            let number = Double(match.1), number.isFinite
        else { return false }
        let provided = String(match.2).clean
        let converted: Double
        if provided == unit {
            converted = number
        } else {
            guard let from = FormulaUnit.parse(provided), let to = FormulaUnit.parse(unit),
                from.dimensions == to.dimensions
            else { return false }
            converted = number * (from.scale / to.scale)
        }
        guard converted.isFinite else { return false }
        // Account only for the last displayed digit and floating-point conversion error.
        let rounding = max(abs(value) * 5.1e-14, max(value.ulp, converted.ulp) * 8)
        return abs(converted - value) <= tolerance + rounding
    }
}

/// No evaluation through scripting runtimes or reflection. Tokens are
/// restricted to arithmetic, the listed functions and declared variables.
private struct UndefinedCalculation: Error {}

private struct Arithmetic {
    private var rest: Substring
    private let variables: [String: Double]
    private(set) var used = Set<String>()

    init(_ expression: String, variables: [String: Double]) {
        let input =
            expression
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "·", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-")
        rest = input[...]
        self.variables = variables
    }

    mutating func evaluate() throws -> Double {
        let value = try sum(0)
        guard rest.isEmpty else {
            throw LibraryError("Unexpected “\(rest.prefix(10))”. Use * for multiplication.")
        }
        return value
    }

    private mutating func take(_ token: Character) -> Bool {
        rest = rest.drop(while: \.isWhitespace)
        guard rest.first == token else { return false }
        rest.removeFirst()
        return true
    }

    private func finite(_ x: Double) throws -> Double {
        guard x.isFinite else { throw UndefinedCalculation() }
        return x
    }

    private mutating func sum(_ depth: Int) throws -> Double {
        var value = try product(depth)
        while true {
            if take("+") {
                value += try product(depth)
            } else if take("-") {
                value -= try product(depth)
            } else {
                return try finite(value)
            }
        }
    }

    private mutating func product(_ depth: Int) throws -> Double {
        var value = try factor(depth)
        while true {
            if take("*") {
                value *= try factor(depth)
            } else if take("/") {
                value /= try factor(depth)
            } else {
                return try finite(value)
            }
        }
    }

    // Powers associate to the right and bind more tightly than unary signs.
    private mutating func factor(_ depth: Int) throws -> Double {
        guard depth < 24 else { throw LibraryError("Simplify the nested calculation.") }
        if take("-") { return try -factor(depth + 1) }
        if take("+") { return try factor(depth + 1) }
        let value = try atom(depth)
        if take("^") {
            let exponent = try factor(depth + 1)
            return try finite(pow(value, exponent))
        }
        return try finite(value)
    }

    private mutating func atom(_ depth: Int) throws -> Double {
        if take("(") {
            let value = try sum(depth + 1)
            guard take(")") else { throw LibraryError("Close the parentheses in the calculation.") }
            return value
        }
        if let match = rest.prefixMatch(of: /(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[Ee][+-]?[0-9]+)?/),
            let number = Double(match.0), number.isFinite
        {
            rest = rest[match.range.upperBound...]
            return number
        }
        if take("π") { return .pi }
        guard let match = rest.prefixMatch(of: /[A-Za-z][A-Za-z0-9_]*/) else {
            throw LibraryError("Use a number, a variable or parentheses in the calculation.")
        }
        let name = String(match.0)
        rest = rest[match.range.upperBound...]
        if take("(") {
            let input = try sum(depth + 1)
            guard take(")") else { throw LibraryError("Close the parentheses after \(name).") }
            switch name {
            case "sqrt": return try finite(sqrt(input))
            case "abs": return abs(input)
            case "sin": return sin(input)
            case "cos": return cos(input)
            case "tan": return try finite(tan(input))
            case "ln": return try finite(log(input))
            case "log10": return try finite(log10(input))
            case "exp": return try finite(exp(input))
            default: throw LibraryError("Unknown function \(name). Use * for multiplication.")
            }
        }
        if name == "pi" { return .pi }
        if name == "e" { return exp(1) }
        guard let value = variables[name] else { throw LibraryError("Unknown variable \(name).") }
        used.insert(name)
        return value
    }
}

/// Scale each supported symbol to SI base dimensions. An unrecognized
/// unit can still be used as a literal label, never as a conversion.
private struct FormulaUnit {
    var scale: Double
    var dimensions: [Int]

    init(
        _ scale: Double = 1, m: Int = 0, kg: Int = 0, s: Int = 0,
        a: Int = 0, mol: Int = 0, rad: Int = 0, kelvin: Int = 0
    ) {
        self.scale = scale
        self.dimensions = [m, kg, s, a, mol, rad, kelvin]
    }

    private static let metric: [String: Self] = [
        "m": .init(m: 1), "g": .init(0.001, kg: 1), "s": .init(s: 1),
        "A": .init(a: 1), "mol": .init(mol: 1), "K": .init(kelvin: 1), "rad": .init(rad: 1),
        "L": .init(0.001, m: 3), "l": .init(0.001, m: 3), "Hz": .init(s: -1),
        "N": .init(m: 1, kg: 1, s: -2), "Pa": .init(m: -1, kg: 1, s: -2),
        "J": .init(m: 2, kg: 1, s: -2), "W": .init(m: 2, kg: 1, s: -3),
        "Wh": .init(3600, m: 2, kg: 1, s: -2), "C": .init(s: 1, a: 1),
        "V": .init(m: 2, kg: 1, s: -3, a: -1), "Ω": .init(m: 2, kg: 1, s: -3, a: -2),
        "F": .init(m: -2, kg: -1, s: 4, a: 2), "H": .init(m: 2, kg: 1, s: -2, a: -2),
        "T": .init(kg: 1, s: -2, a: -1), "Wb": .init(m: 2, kg: 1, s: -2, a: -1),
    ]
    private static let other: [String: Self] = [
        "min": .init(60, s: 1), "h": .init(3600, s: 1), "day": .init(86400, s: 1),
        "°": .init(.pi / 180, rad: 1), "in": .init(0.0254, m: 1), "ft": .init(0.3048, m: 1),
        "yd": .init(0.9144, m: 1), "mi": .init(1609.344, m: 1), "lb": .init(0.45359237, kg: 1),
        "mph": .init(0.44704, m: 1, s: -1), "kph": .init(1 / 3.6, m: 1, s: -1),
    ]
    private static let names = [
        "meter": "m", "metre": "m", "centimeter": "cm", "centimetre": "cm",
        "kilometer": "km", "kilometre": "km", "millimeter": "mm", "millimetre": "mm",
        "second": "s", "sec": "s", "minute": "min", "hour": "h", "hr": "h", "day": "day",
        "gram": "g", "kilogram": "kg", "newton": "N", "joule": "J", "watt": "W",
        "liter": "L", "litre": "L", "volt": "V", "amp": "A", "ampere": "A", "ohm": "Ω",
        "coulomb": "C", "pascal": "Pa", "degree": "°", "radian": "rad",
        "inch": "in", "inches": "in", "foot": "ft", "feet": "ft", "mile": "mi", "pound": "lb",
    ]
    private static let prefixes: [Character: Double] = [
        "T": 1e12, "G": 1e9, "M": 1e6, "k": 1e3, "h": 1e2, "d": 1e-1, "c": 1e-2,
        "m": 1e-3, "μ": 1e-6, "µ": 1e-6, "u": 1e-6, "n": 1e-9, "p": 1e-12,
    ]

    private static func symbol(_ raw: String) -> Self? {
        let word = raw.lowercased()
        let singular = word.hasSuffix("s") ? String(word.dropLast()) : word
        let name = names[word] ?? names[singular] ?? raw
        if let value = metric[name] ?? other[name] { return value }
        guard let first = name.first, let factor = prefixes[first],
            var value = metric[String(name.dropFirst())]
        else { return nil }
        value.scale *= factor
        return value
    }

    static func parse(_ input: String) -> Self? {
        guard !input.isEmpty, input.utf8.count <= 48 else { return nil }
        let normalized =
            input
            .replacingOccurrences(of: " per ", with: "/")
            .replacingOccurrences(of: "⁻", with: "^-")
            .replacingOccurrences(of: "¹", with: "1")
            .replacingOccurrences(of: "²", with: "2")
            .replacingOccurrences(of: "³", with: "3")
        var rest = normalized[...]
        var sign = 1
        var result = Self()
        while !rest.isEmpty {
            guard let part = rest.prefixMatch(of: /([A-Za-zµμΩ°]+)(?:\^?(-?[1-6]))?/),
                let component = symbol(String(part.1))
            else { return nil }
            let power = sign * (part.2.flatMap { Int($0) } ?? 1)
            result.scale *= pow(component.scale, Double(power))
            guard result.scale.isFinite, result.scale > 0 else { return nil }
            for i in result.dimensions.indices {
                result.dimensions[i] += component.dimensions[i] * power
            }
            rest = rest[part.range.upperBound...]
            if rest.isEmpty { break }
            guard let op = rest.prefixMatch(of: /\s*([*·×\/])\s*|\s+/) else { return nil }
            sign = op.1 == "/" ? -1 : 1
            rest = rest[op.range.upperBound...]
            if rest.isEmpty { return nil }
        }
        return result
    }
}
