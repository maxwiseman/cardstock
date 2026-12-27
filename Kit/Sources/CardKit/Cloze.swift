import Foundation

/// A reversible edit of a card's two plain-text fields. Multiple selections
/// share one prompt, with answers ordered as the blanks appear in the text.
public struct Cloze: Sendable {
    public static let blank = "[…]"
    public let originalFront: String
    public let originalBack: String
    public let front: String
    private let answers: [String]
    public var answer: String { answers.joined(separator: ", ") }
    public let replacesAnswer: Bool
    public let insertion: String.Index

    public init?(
        front: String, back: String = "", selections: [Range<String.Index>], previous: Cloze? = nil
    ) {
        // Plain typing updates the insertion point on every keystroke.
        // Return before scanning even a long imported prompt.
        guard !selections.isEmpty, selections.allSatisfy({ !$0.isEmpty }) else { return nil }
        let prior = previous.flatMap { $0.front == front && $0.answer == back ? $0.answers : nil } ?? []
        let existing = front.ranges(of: Self.blank)
        guard existing.count == prior.count else { return nil }

        var prompt = ""
        var answers = [String]()
        var cursor = front.startIndex
        var nextBlank = 0
        var parts = [String]()
        for selection in selections.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard selection.lowerBound >= cursor, selection.upperBound <= front.endIndex,
                let lower = selection.lowerBound.samePosition(in: front),
                let upper = selection.upperBound.samePosition(in: front)
            else { return nil }
            let selected = front[lower..<upper]
            guard let first = selected.firstIndex(where: { !$0.isWhitespace }),
                let last = selected.lastIndex(where: { !$0.isWhitespace })
            else { return nil }
            let end = front.index(after: last)
            while nextBlank < existing.count, existing[nextBlank].upperBound <= first {
                answers.append(prior[nextBlank])
                nextBlank += 1
            }
            guard nextBlank == existing.count || end <= existing[nextBlank].lowerBound else { return nil }
            let before = String(front[cursor..<first])
            let answer = String(front[first..<end])
            parts.append(contentsOf: [before, answer])
            prompt += before + Self.blank
            answers.append(answer)
            cursor = end
        }
        answers.append(contentsOf: prior.dropFirst(nextBlank))
        let tail = String(front[cursor...])
        prompt += tail
        guard !prompt.replacingOccurrences(of: Self.blank, with: "").clean.isEmpty else { return nil }

        // A whole equation can be hidden. Cutting through its delimiters or
        // commands would leave invalid LaTeX on one or both sides.
        func formulas(_ string: String) -> [MathMarkup.Run] {
            MathMarkup(string).runs.filter {
                if case .text = $0 { return false }
                return true
            }
        }
        let originalMath = formulas(front)
        if !originalMath.isEmpty, (parts + [tail]).flatMap(formulas) != originalMath { return nil }

        self.originalFront = front
        self.originalBack = back
        self.front = prompt
        self.answers = answers
        self.insertion = prompt.index(prompt.endIndex, offsetBy: -tail.count)
        self.replacesAnswer = prior.isEmpty && !back.clean.isEmpty && back.clean != answers.joined(separator: ", ")
    }
}
