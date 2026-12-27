import Foundation

/// Parse each note once, including when Anki has generated many cards for it.
enum AnkiNote {
    case ordinary([String])
    case diagram(AnkiImageOcclusion)
    case unsupportedDiagram

    init(_ raw: String, layout: AnkiImageOcclusion.Layout?) {
        let fields = raw.components(separatedBy: "\u{1f}")
        if let layout {
            self = AnkiImageOcclusion(fields, layout: layout).map(Self.diagram) ?? .unsupportedDiagram
        } else if raw.contains("::image-occlusion:"), raw.firstMatch(of: /\{\{c[0-9]+::image-occlusion:/) != nil {
            // Never show the encoded shape data as a cloze answer.
            self = .unsupportedDiagram
        } else {
            self = .ordinary(fields)
        }
    }
}

/// Native Anki 26.11 image occlusion. Anki stores answers in the image
/// itself. Back Extra is shared across targets and cannot serve as a label.
struct AnkiImageOcclusion {
    /// Anki can export either raw notes or rendered cards as text. Both
    /// lose the diagram. Check for the native template's specific output
    /// before the HTML reader removes its canvas and leaves just the button.
    static func isTextExport(front: String, back: String, html: Bool, columns: Int) -> Bool {
        if front.prefixMatch(of: /\{\{c[0-9]+::image-occlusion:/) != nil,
            back.isEmpty || (html && back.hasPrefix("<img "))
        {
            return true
        }
        guard columns == 2 else { return false }
        if html {
            return front.contains(#"<canvas id="image-occlusion-canvas">"#)
                && front.contains("anki.imageOcclusion.setup()")
        }
        // Without HTML, Anki repeats the question before the stripped
        // canvas (18+ spaces) and the stock Toggle Masks button caption.
        guard back.hasPrefix(front) else { return false }
        let suffix = back.dropFirst(front.count)
        guard front.isEmpty || suffix.hasPrefix(String(repeating: " ", count: 18)) else { return false }
        let button = suffix.drop(while: { $0 == " " })
        return button == "Toggle Masks" || button.hasPrefix("Toggle Masks  ")
    }

    /// OriginalStockKind.IMAGE_OCCLUSION and the stock note's field tags are
    /// stable across translated, renamed and reordered fields.
    static let stockKind = 6
    struct Layout {
        enum Role: Int { case occlusion, image, header, backExtra, comments }
        var positions: [Role: Int] = [:]

        mutating func add(tag: Int?, index: Int) {
            guard let tag, let role = Role(rawValue: tag) else { return }
            // An ambiguous mapping cannot safely identify an image or mask.
            positions[role] = positions[role] == nil ? index : -1
        }
    }

    let image: String
    let prompt: String
    let omitsExtras: Bool
    private(set) var masks: [Int: OcclusionMask] = [:]

    init?(_ fields: [String], layout: Layout) {
        func field(_ role: Layout.Role) -> String? {
            guard let index = layout.positions[role], fields.indices.contains(index) else { return nil }
            return fields[index]
        }
        guard let raw = field(.occlusion), let picture = field(.image), let prompt = field(.header) else {
            return nil
        }
        let source = AnkiSide(picture)
        let header = AnkiSide(prompt)
        guard let image = source.image, !source.multiple, source.audio == nil, source.text.isEmpty,
            header.image == nil, header.audio == nil, !header.text.contains("::image-occlusion:"),
            prompt.firstMatch(of: /(?i)<(?:audio|video|object|iframe)\b/) == nil
        else { return nil }
        self.image = image
        self.prompt = header.text.isEmpty ? "Name the hidden label." : header.text
        omitsExtras = [field(.backExtra), field(.comments)].contains { !($0 ?? "").clean.isEmpty }

        // Anki writes oi=1 for Hide All. A c0 overlay also affects every
        // question on the note. Neither can be dropped without changing it.
        guard !raw.contains(":oi=") else { return nil }
        var remaining = raw[...]
        var seen = Set<Int>()
        while !remaining.isEmpty {
            guard
                let shape = remaining.prefixMatch(
                    of: /\s*\{\{c([0-9]+)::image-occlusion:([^{}]+)\}\}(?:<br\s*\/?>)?\s*/),
                let number = UInt16(shape.1), number > 0
            else { return nil }
            let index = Int(number) - 1
            // A repeated ordinal groups multiple masks into one question.
            // Other Hide One targets on the same note remain independent.
            masks[index] = seen.insert(index).inserted ? Self.rectangle(shape.2) : nil
            remaining = remaining[shape.range.upperBound...]
        }
        guard !masks.isEmpty else { return nil }
    }

    private static func rectangle(_ shape: Substring) -> OcclusionMask? {
        let parts = shape.split(separator: ":", maxSplits: 6, omittingEmptySubsequences: false)
        guard parts.first == "rect", (5...6).contains(parts.count) else { return nil }
        var dimensions: [Substring: Double] = [:]
        for part in parts.dropFirst() {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, ["left", "top", "width", "height", "angle"].contains(pair[0]),
                pair[1].utf8.count <= 20, pair[1].wholeMatch(of: /(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)/) != nil,
                let number = Double(pair[1]),
                dimensions.updateValue(number, forKey: pair[0]) == nil
            else { return nil }
        }
        guard let x = dimensions["left"], let y = dimensions["top"],
            let width = dimensions["width"], let height = dimensions["height"],
            dimensions["angle", default: 0] == 0
        else { return nil }
        return OcclusionMask(x: x, y: y, width: width, height: height)
    }
}
