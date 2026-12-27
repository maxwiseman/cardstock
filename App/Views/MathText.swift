import CardKit
import SwiftMath
import SwiftUI

/// Shared native typesetting. Always keep an editable source string, even
/// when a command is unsupported or a formula is still being written.
@MainActor final class Formula {
    let image: MTImage
    /// Distance from the image's bottom edge to the math baseline.
    let baseline: CGFloat
    private static let cache: NSCache<NSString, Formula> = {
        let cache = NSCache<NSString, Formula>()
        cache.countLimit = 180
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    private init(image: MTImage, baseline: CGFloat) {
        self.image = image
        self.baseline = baseline
    }

    static func typeset(_ latex: String, size: CGFloat, display: Bool) -> Formula? {
        let pointSize = min(40, max(10, size.rounded()))
        let key = "\(pointSize):\(display):\(latex)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard !latex.isEmpty, latex.utf8.count <= 1024 else { return nil }
        var depth = 0
        for c in latex {
            if c == "{" { depth += 1 }
            if c == "}" { depth -= 1 }
            if depth > 24 || depth < -24 { return nil }
        }
        let mode: MTMathUILabelMode = display ? .display : .text
        // Reject malformed or excessively wide input before allocating any
        // bitmap, including for math imported from a third-party collection.
        let measure = MTMathUILabel(frame: .zero)
        measure.displayErrorInline = false
        measure.labelMode = mode
        measure.fontSize = pointSize
        measure.latex = latex
        guard measure.error == nil else { return nil }
        let bounds = measure.intrinsicContentSize
        guard bounds.width > 0, bounds.height > 0, bounds.width < 4096,
            bounds.height < 1200, bounds.width * bounds.height < 500_000
        else { return nil }
        var renderer = MathImage(latex: latex, fontSize: pointSize, textColor: .black, labelMode: mode)
        renderer.contentInsets = .init(top: 1, left: 1, bottom: 1, right: 1)
        let (error, image, metrics) = renderer.asImage()
        guard error == nil, let image, let metrics else { return nil }
        #if os(macOS)
            image.isTemplate = true
        #endif
        // SwiftMath centers the glyphs inside its rounded-up canvas and
        // reserves at least half an em for short runs. Use the actual drawing
        // origin so inline radicals, variables and fractions share a baseline.
        let insets = renderer.contentInsets
        let height = max(metrics.ascent + metrics.descent, pointSize / 2)
        let extra = image.size.height - insets.top - insets.bottom - height
        let baseline = metrics.descent + insets.bottom + extra / 2
        let result = Formula(image: image, baseline: baseline)
        cache.setObject(result, forKey: key, cost: Int(image.size.width * image.size.height * 24))
        return result
    }

    var graphic: Image {
        #if os(macOS)
            Image(nsImage: image).renderingMode(.template)
        #else
            Image(uiImage: image).renderingMode(.template)
        #endif
    }
}

struct MathText: View {
    let source: String
    let size: CGFloat
    let inlineSize: CGFloat
    let centered: Bool
    var compact = false
    var showsErrors = false

    init(
        _ source: String, size: CGFloat = 16, inlineSize: CGFloat? = nil, centered: Bool = false, compact: Bool = false,
        showsErrors: Bool = false
    ) {
        self.source = source
        self.size = size
        self.inlineSize = inlineSize ?? size
        self.centered = centered
        self.compact = compact
        self.showsErrors = showsErrors
    }

    private enum Block {
        case paragraph(Text)
        case equation(Formula)
        case failed(String)
    }

    var body: some View {
        let markup = MathMarkup(source)
        if markup.hasMath {
            let parts = blocks(markup)
            VStack(alignment: centered ? .center : .leading, spacing: compact ? 2 : 9) {
                ForEach(parts.indices, id: \.self) { index in
                    switch parts[index] {
                    case .paragraph(let text): text
                    case .equation(let formula):
                        formula.graphic.resizable().scaledToFit()
                            .frame(maxWidth: formula.image.size.width, maxHeight: formula.image.size.height)
                    case .failed(let code):
                        Text(verbatim: code).font(.system(.body, design: .monospaced))
                        if showsErrors {
                            Label(
                                "Check the LaTeX syntax or use a simpler expression.",
                                systemImage: "exclamationmark.triangle"
                            )
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(source)
        } else {
            Text(verbatim: source)
        }
    }

    private func blocks(_ markup: MathMarkup) -> [Block] {
        var result: [Block] = []
        var text: Text?
        func append(_ next: Text) {
            if let previous = text { text = Text("\(previous)\(next)") } else { text = next }
        }
        func finish() {
            if let text { result.append(.paragraph(text)) }
            text = nil
        }
        guard markup.runs.count <= 140 else { return [.paragraph(Text(verbatim: source))] }
        for (index, run) in markup.runs.enumerated() {
            switch run {
            case .text(var string):
                // Keep a short inline variable with its noun at a line break.
                if string.last == " ", index + 1 < markup.runs.count,
                    case .inline(let code) = markup.runs[index + 1], code.count <= 5
                {
                    string.removeLast()
                    string += "\u{00A0}\u{2060}"
                }
                if index > 0, case .display = markup.runs[index - 1], string.first == "\n" { string.removeFirst() }
                if index + 1 < markup.runs.count, case .display = markup.runs[index + 1], string.last == "\n" {
                    string.removeLast()
                }
                if !string.isEmpty { append(Text(verbatim: string)) }
            case .inline(let expression), .display(let expression):
                let display = {
                    if case .display = run { return true }
                    return false
                }()
                let pointSize = !display && markup.runs.count > 1 ? inlineSize : size
                guard let formula = Formula.typeset(expression, size: pointSize, display: display && !compact) else {
                    finish()
                    result.append(.failed(expression))
                    continue
                }
                if !compact && (display || markup.runs.count == 1 || formula.image.size.width > 200) {
                    finish()
                    result.append(.equation(formula))
                } else {
                    append(Text(formula.graphic).baselineOffset(-formula.baseline))
                }
            }
        }
        finish()
        return result
    }
}

#if os(macOS)
    extension Formula {
        static func attributed(_ source: String, font: NSFont, color: NSColor) -> NSAttributedString? {
            let markup = MathMarkup(source)
            guard markup.hasMath, markup.runs.count < 80 else { return nil }
            let text = NSMutableAttributedString()
            for run in markup.runs {
                let value: String
                switch run {
                case .text(let words): value = words
                case .inline(let code), .display(let code):
                    if let formula = typeset(code, size: font.pointSize * 1.14, display: false) {
                        let attachment = NSTextAttachment()
                        // NSTextAttachment draws the bitmap literally, ignoring
                        // the template tint SwiftUI applies to the same image.
                        let mask = formula.image
                        let size = mask.size
                        attachment.image = NSImage(size: size, flipped: false) { rect in
                            mask.draw(in: rect)
                            color.setFill()
                            rect.fill(using: .sourceIn)
                            return true
                        }
                        let factor = min(1, 32 / max(1, size.height))
                        attachment.bounds = CGRect(
                            x: 0, y: -formula.baseline * factor, width: size.width * factor,
                            height: size.height * factor
                        )
                        text.append(NSAttributedString(attachment: attachment))
                        continue
                    }
                    value = code
                }
                text.append(NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color]))
            }
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
            return text
        }
    }
#endif
