import Foundation

/// Stored text always remains the user's source. Renderers consume the runs
/// below, and text export can convert dollar delimiters to Anki MathJax.
public struct MathMarkup: Sendable {
    public enum Run: Equatable, Sendable {
        case text(String)
        case inline(String)
        case display(String)
    }
    public let runs: [Run]
    public var hasMath: Bool {
        runs.contains {
            if case .text = $0 { return false }
            return true
        }
    }

    private static let delimiters: [(String, String, Bool)] = [
        (#"\("#, #"\)"#, false), (#"\["#, #"\]"#, true),
        ("[$$]", "[/$$]", true), ("[$]", "[/$]", false), ("[latex]", "[/latex]", true),
        ("$$", "$$", true), ("$", "$", false),
    ]

    public init(_ source: String) {
        guard source.contains("$") || source.contains(#"\"#) || source.contains("[latex]") else {
            runs = [.text(source)]
            return
        }
        var out = [Run]()
        var start = source.startIndex
        var i = start
        while i < source.endIndex {
            let current = source[i]
            let next = source.index(after: i)
            if current == "\\", next < source.endIndex, source[next] == "$" || source[next] == "\\" {
                i = source.index(after: next)
                continue
            }
            guard current == "\\" || current == "$" || current == "[",
                let (begin, end, display) = Self.delimiters.first(where: { source[i...].hasPrefix($0.0) })
            else {
                i = next
                continue
            }
            let inner = source.index(i, offsetBy: begin.count)
            guard inner < source.endIndex, begin != "$" || !source[inner].isWhitespace else {
                i = inner
                continue
            }
            let bound = source.index(inner, offsetBy: 2050, limitedBy: source.endIndex) ?? source.endIndex
            var search = inner
            var found = false
            while search < bound, let close = source[search..<bound].range(of: end) {
                if begin == "$" || begin == "$$" {
                    if close.lowerBound > inner && source[source.index(before: close.lowerBound)] == "\\" {
                        search = close.upperBound
                        continue
                    }
                    if begin == "$"
                        && (close.lowerBound == inner || source[source.index(before: close.lowerBound)].isWhitespace
                            || (close.upperBound < source.endIndex && source[close.upperBound].isNumber)
                            || source[inner..<close.lowerBound].contains("\n"))
                    {
                        break
                    }
                }
                var expression = String(source[inner..<close.lowerBound]).clean
                if begin == "[latex]", expression.first == "$", expression.last == "$", expression.count > 2 {
                    expression = String(expression.dropFirst().dropLast()).clean
                }
                guard !expression.isEmpty, expression.count <= 2048 else { break }
                if i > start { out.append(.text(String(source[start..<i]))) }
                out.append(display ? .display(expression) : .inline(expression))
                start = close.upperBound
                i = start
                found = true
                break
            }
            if !found { i = inner }
        }
        if start < source.endIndex { out.append(.text(String(source[start...]))) }
        runs = out
    }

    public var ankiText: String {
        runs.map { run in
            switch run {
            case .text(let value): value
            case .inline(let value): "\\(" + value + "\\)"
            case .display(let value): "\\[" + value + "\\]"
            }
        }.joined()
    }
}
