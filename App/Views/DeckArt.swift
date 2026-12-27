import CardKit
import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

extension Theme {
    var palette: (UInt32, UInt32, UInt32) {
        switch self {
        case .iris: (0xD5C9FF, 0x372366, 0x8064D2)
        case .citrus: (0xFFBE94, 0x692912, 0xE76531)
        case .mint: (0xAEE6CA, 0x10483E, 0x27946D)
        case .sky: (0xADDAFF, 0x113D68, 0x388BDA)
        case .rose: (0xF8BDD4, 0x702340, 0xD64D84)
        case .sand: (0xF8DF91, 0x583810, 0xC38B20)
        }
    }
    var paper: Color { Color(hex: palette.0) }
    var ink: Color { Color(hex: palette.1) }
    var accent: Color { Color(hex: palette.2) }
}

extension DeckIcon {
    var symbol: String {
        switch self {
        case .planet: "sparkles"
        case .sunburst: "sun.max.fill"
        case .orbit: "circle.dotted"
        case .wave: "waveform"
        case .globe: "globe"
        case .spiral: "square.stack.3d.up.fill"
        case .atom: "atom"
        case .book: "book.fill"
        case .bolt: "bolt.fill"
        case .leaf: "leaf.fill"
        case .formula: "function"
        case .landmark: "building.columns.fill"
        }
    }
    var usesSymbol: Bool {
        switch self {
        case .atom, .book, .bolt, .leaf, .formula, .landmark: true
        default: false
        }
    }
}

private extension EnvironmentValues {
    @Entry var stackPressed = false
}

/// Apply feedback only to the artwork. A plain button dims each layer
/// independently, letting the cards underneath show through the front.
struct DeckStackButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.environment(\.stackPressed, configuration.isPressed)
    }
}

struct DeckStack: View {
    static let aspect: CGFloat = 1.51
    let summary: DeckSummary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.stackPressed) private var pressed
    @State private var hovered = false
    @State private var preview = 0

    var body: some View {
        GeometryReader { proxy in
            // Grid measurement can briefly propose zero height during a sidebar resize.
            // Keep inset borders and the illustration valid until the stack is placed.
            let w = max(4, proxy.size.width)
            let lift = w * 0.055
            let h = max(4, proxy.size.height - lift)
            let active = hovered && !reduceMotion
            let dense = prompt.count > 24 || prompt.contains("\n")
            let mini = w < 115
            let shape = RoundedRectangle(cornerRadius: w * 0.062, style: .continuous)
            let theme = summary.deck.theme
            ZStack {
                ForEach([3, 2, 1], id: \.self) { n in
                    let depth = CGFloat(n)
                    shape.fill(theme.paper.mix(with: theme.accent, by: depth * 0.16))
                        .overlay(shape.strokeBorder(theme.ink.opacity(0.14), lineWidth: 0.65))
                        .overlay(shape.inset(by: 0.8).stroke(.white.opacity(0.38), lineWidth: 0.8))
                        .shadow(color: theme.ink.opacity(0.15), radius: n == 3 ? 7 : 1, y: 2)
                        .scaleEffect(x: 1 - depth * 0.036, y: 1, anchor: .top)
                        .offset(y: -depth * lift / 3)
                        .rotationEffect(.degrees(active ? Double(n) * 1.65 : 0), anchor: .bottom)
                }
                ZStack(alignment: .topLeading) {
                    shape.fill(
                        LinearGradient(
                            colors: [theme.paper.mix(with: .white, by: 0.28), theme.paper],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                    DeckIllustration(theme: theme, icon: summary.deck.coverIcon, croppedCover: true)
                        .frame(width: h * (dense ? 0.80 : 0.97), height: h * (dense ? 0.80 : 0.97))
                        .offset(x: w - h * (dense ? 0.60 : 0.74), y: -h * 0.24)
                    VStack(alignment: .leading, spacing: 0) {
                        if mini {
                            Image(systemName: summary.deck.coverIcon.symbol).foregroundStyle(theme.ink).font(.caption)
                        } else if summary.total > 0 {
                            Text(String(format: "%02d / %02d", preview + 1, summary.total))
                                .monospacedDigit()
                                .font(.system(size: max(10, w * 0.042), weight: .medium, design: .monospaced))
                                .foregroundStyle(theme.ink.opacity(0.7))
                        }
                        Spacer()
                        MathText(mini ? "" : prompt, size: w * 0.083, compact: true)
                            .font(.system(size: w * 0.097, weight: .medium, design: .serif))
                            .kerning(-0.45)
                            .lineLimit(3)
                            .minimumScaleFactor(0.72)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: w * (dense ? 0.58 : 0.68), alignment: .leading)
                            .foregroundStyle(theme.ink)
                            .contentTransition(.opacity)
                    }
                    .padding(w * 0.076)
                }
                .frame(width: w, height: h, alignment: .topLeading)
                .clipShape(shape)
                .overlay(shape.strokeBorder(theme.ink.opacity(0.15), lineWidth: 0.6))
                .overlay(shape.inset(by: 0.8).stroke(.white.opacity(0.48), lineWidth: 0.9))
                .shadow(color: theme.ink.opacity(0.12), radius: 2, y: 2)
                .rotation3DEffect(.degrees(active ? -5 : 0), axis: (1, 0, 0), anchor: .bottom, perspective: 0.42)
                .offset(y: active ? -3 : 0)
            }
            .frame(width: w, height: h)
            .offset(y: lift)
        }
        .aspectRatio(Self.aspect, contentMode: .fit)
        .animation(.spring(duration: 0.29, bounce: 0.1), value: hovered)
        .scaleEffect(pressed ? 0.965 : 1)
        .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: pressed)
        .onHover { inside in hovered = inside }
        .task(id: hovered) {
            guard hovered && !reduceMotion && summary.previews.count > 1 else {
                preview = 0
                return
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1.7)) } catch { return }
                withAnimation(.easeInOut(duration: 0.2)) { preview = (preview + 1) % max(1, summary.previews.count) }
            }
        }
        .accessibilityHidden(true)
    }

    var prompt: String {
        guard summary.previews.indices.contains(preview) else { return "New deck" }
        let text = summary.previews[preview]
        return text.isEmpty ? "Media card" : text
    }
}

/// Draw in a 200-point square to preserve the
/// weight and spacing of the lines as the library grid adapts.
struct DeckIllustration: View {
    let theme: Theme
    var icon: DeckIcon? = nil
    // Only the cover crops the top-right corner. Standalone previews use the
    // center of the square for both the rings and their symbol.
    var croppedCover = false
    var body: some View {
        let artwork = icon ?? theme.defaultIcon
        let center = croppedCover ? CGPoint(x: 84, y: 117) : CGPoint(x: 100, y: 100)
        Canvas { context, size in
            context.scaleBy(x: size.width / 200, y: size.height / 200)
            context.translateBy(x: 100, y: 100)
            let ink = GraphicsContext.Shading.color(theme.ink.opacity(0.72))
            let color = GraphicsContext.Shading.color(theme.accent)
            let pale = GraphicsContext.Shading.color(.white.opacity(0.6))
            func circle(_ r: CGFloat, x: CGFloat = 0, y: CGFloat = 0) -> Path {
                Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
            }
            func star(_ point: CGPoint, radius: CGFloat) -> Path {
                var p = Path()
                let x = point.x
                let y = point.y
                p.move(to: CGPoint(x: x, y: y - radius))
                for i in 1...4 {
                    let angle = CGFloat(i) * .pi / 2
                    p.addQuadCurve(to: CGPoint(x: x + radius * sin(angle), y: y - radius * cos(angle)), control: point)
                }
                return p
            }
            switch artwork {
            case .planet:
                context.rotate(by: .degrees(-29))
                for r in stride(from: 48, through: 104, by: 8) {
                    let rect = CGRect(x: -r, y: -r / 3, width: r * 2, height: r * 2 / 3)
                    context.stroke(Path(ellipseIn: rect), with: ink, lineWidth: 0.9)
                }
                context.fill(circle(39), with: color)
                context.drawLayer { layer in
                    layer.clip(to: circle(39))
                    for i in stride(from: -42, through: 42, by: 4) {
                        let r = CGFloat(i)
                        var p = Path()
                        p.move(to: CGPoint(x: -44, y: r))
                        p.addQuadCurve(to: CGPoint(x: 44, y: r), control: CGPoint(x: 0, y: r + 22))
                        layer.stroke(p, with: pale, lineWidth: 1.1)
                    }
                }
                context.fill(circle(8, x: -69, y: 19), with: ink)
                context.fill(star(CGPoint(x: -57, y: 57), radius: 13), with: color)
                context.fill(star(CGPoint(x: -74, y: -36), radius: 9), with: ink)
            case .sunburst:
                context.rotate(by: .degrees(22))
                for i in 0..<24 {
                    var blade = Path()
                    blade.move(to: .zero)
                    blade.addCurve(
                        to: CGPoint(x: 93, y: 0), control1: CGPoint(x: 17, y: -25), control2: CGPoint(x: 68, y: -31))
                    blade.addQuadCurve(to: .zero, control: CGPoint(x: 46, y: -25))
                    context.fill(blade, with: i.isMultiple(of: 3) ? ink : color)
                    context.rotate(by: .degrees(15))
                }
                context.fill(circle(12), with: pale)
            case .orbit:
                context.rotate(by: .degrees(-32))
                for n in 0..<26 {
                    let d = CGFloat(n)
                    context.stroke(
                        Path(ellipseIn: CGRect(x: -80 + d, y: -40 - d * 1.5, width: 160 - d * 2, height: 80 + d * 3)),
                        with: n.isMultiple(of: 4) ? ink : color, lineWidth: 1.1)
                    context.rotate(by: .degrees(6.92))
                }
                context.fill(star(CGPoint(x: -65, y: 61), radius: 14), with: color)
            case .wave:
                context.rotate(by: .degrees(-30))
                for i in 0..<25 {
                    let d = CGFloat(i) * 5
                    var wave = Path()
                    wave.move(to: CGPoint(x: -95, y: -70 + d))
                    wave.addCurve(
                        to: CGPoint(x: 95, y: 8 + d * 0.45), control1: CGPoint(x: -35, y: 110 + d * 0.22),
                        control2: CGPoint(x: 28, y: -143 + d))
                    context.stroke(wave, with: i.isMultiple(of: 5) ? ink : color, lineWidth: 1.65)
                }
            case .globe:
                context.rotate(by: .degrees(28))
                context.fill(circle(75), with: color)
                for i in 1...9 {
                    let x = CGFloat(i) * 8.3
                    context.stroke(
                        Path(ellipseIn: CGRect(x: -x, y: -75, width: x * 2, height: 150)), with: pale, lineWidth: 1)
                }
                for i in -8...8 {
                    let y = CGFloat(i) * 8.3
                    let x = sqrt(75 * 75 - y * y)
                    var line = Path()
                    line.move(to: CGPoint(x: -x, y: y))
                    line.addLine(to: CGPoint(x: x, y: y))
                    context.stroke(line, with: pale, lineWidth: 1)
                }
                context.fill(star(CGPoint(x: -28, y: 72), radius: 17), with: ink)
            case .spiral:
                for i in 0..<21 {
                    let d = CGFloat(i) * 3.8
                    let box = CGRect(
                        x: -78 + d * 0.78, y: -78 + d * 0.78, width: 156 - 1.56 * d, height: 156 - 1.56 * d)
                    context.stroke(
                        Path(roundedRect: box, cornerRadius: 8), with: i.isMultiple(of: 3) ? ink : color, lineWidth: 1.5
                    )
                    context.rotate(by: .degrees(6))
                }
            case .atom, .book, .bolt, .leaf, .formula, .landmark:
                context.translateBy(x: center.x - 100, y: center.y - 100)
                for n in 0..<10 {
                    let r = 50 + CGFloat(n) * 3
                    context.stroke(circle(r), with: n == 0 || n == 9 ? ink : color, lineWidth: 0.94)
                }
                context.fill(circle(47), with: .color(theme.paper))
                context.fill(star(CGPoint(x: -60, y: 47), radius: 16), with: ink)
                context.fill(star(CGPoint(x: -74, y: 19), radius: 8), with: color)
            }
        }
        .overlay {
            if artwork.usesSymbol {
                GeometryReader { proxy in
                    Image(systemName: artwork.symbol).resizable().scaledToFit()
                        .foregroundStyle(theme.ink.opacity(0.86))
                        .frame(width: proxy.size.width * 0.32, height: proxy.size.height * 0.32)
                        .position(x: proxy.size.width * center.x / 200, y: proxy.size.height * center.y / 200)
                }
            }
        }
    }
}
