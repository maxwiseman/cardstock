import CardKit
import SwiftUI

/// One card on the composer's table. It leaves the bubble face down, turns over on
/// the way to its place, and turns again to show the answer.
struct DealtCard: View {
    let card: DeckDraft.Card
    let number: Int
    let theme: Theme
    let icon: DeckIcon
    let dealt: Bool
    /// The middle of the bubble in the composer's coordinate space.
    let source: CGPoint
    let remove: (() -> Void)?
    @State private var answer = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(reduceMotion ? .smooth(duration: 0.2) : .spring(duration: 0.5, bounce: 0.2)) {
                answer.toggle()
            }
        } label: {
            Color.clear.aspectRatio(DeckStack.aspect, contentMode: .fit)
                .modifier(
                    Deal(
                        progress: dealt ? 1 : 0, turn: answer ? 1 : 0, source: source, still: reduceMotion,
                        front: face(card.front, answer: false), back: face(card.back, answer: true),
                        cover: cover))
        }
        .buttonStyle(.plain)
        .animation(
            reduceMotion
                ? .smooth(duration: 0.25)
                : dealt
                    ? .spring(duration: 0.72, bounce: 0.24)
                    : .smooth(duration: 0.34).delay(Double(max(0, 8 - number)) * 0.012), value: dealt
        )
        .contextMenu {
            if let remove { Button("Remove Card", systemImage: "trash", role: .destructive, action: remove) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(answer ? "Answer: \(card.back)" : card.front)
        .accessibilityHint(answer ? "Shows the question" : "Shows the answer")
        .accessibilityHidden(!dealt)
        .accessibilityAction { answer.toggle() }
        .accessibilityActions { if let remove { Button("Remove Card", action: remove) } }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 14, style: .continuous) }

    private func paper(_ colors: [Color]) -> some View {
        shape.fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(shape.strokeBorder(theme.ink.opacity(0.15), lineWidth: 0.6))
            .overlay(shape.inset(by: 0.8).stroke(.white.opacity(0.48), lineWidth: 0.9))
    }

    private func face(_ text: String, answer: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(answer ? "Answer" : String(format: "%02d", number))
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(theme.ink.opacity(0.62))
            Spacer(minLength: 0)
            MathText(text, size: 15, compact: true)
                .font(.system(size: 16, weight: .medium, design: .serif)).kerning(-0.25)
                .lineLimit(4).minimumScaleFactor(0.62).multilineTextAlignment(.leading)
                .foregroundStyle(theme.ink)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            paper(
                answer
                    ? [.white, theme.paper.mix(with: .white, by: 0.72)]
                    : [theme.paper.mix(with: .white, by: 0.34), theme.paper])
        }
    }

    private var cover: some View {
        paper([theme.accent, theme.accent.mix(with: theme.ink, by: 0.25)])
            .overlay {
                Image(systemName: icon.symbol).font(.system(size: 30, weight: .medium))
                    .foregroundStyle(theme.paper)
            }
    }
}

/// Interpolates the whole path from the bubble to the card's slot, so an
/// interrupted deal turns around from wherever the card is.
private struct Deal<Front: View, Back: View, Cover: View>: ViewModifier, Animatable {
    var progress: Double
    var turn: Double
    let source: CGPoint
    let still: Bool
    let front: Front
    let back: Back
    let cover: Cover

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(progress, turn) }
        set { (progress, turn) = (newValue.first, newValue.second) }
    }

    func body(content: Content) -> some View {
        let left = still ? 0 : 1 - progress
        let angle = 180 * (turn - left)
        let faceUp = cos(angle * .pi / 180) >= 0
        content
            .overlay {
                ZStack {
                    front.opacity(faceUp ? 1 : 0)
                    Group {
                        // Face down on the way in, then the answer side once it has landed.
                        if angle < 0 { cover } else { back }
                    }
                    .scaleEffect(x: -1).opacity(faceUp ? 0 : 1)
                }
            }
            .compositingGroup()
            .shadow(
                color: .black.opacity(0.16 + 0.14 * max(0, left)), radius: 3 + 14 * max(0, left),
                y: 2 + 10 * max(0, left)
            )
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
            .visualEffect { [progress, source, still] view, proxy in
                let slot = proxy.frame(in: .named(ComposerSpace.name))
                let left = still ? 0 : 1 - progress
                let dx = source.x - slot.midX
                // Swing outward so cards fan out instead of sliding in a straight line.
                let swing = sin(min(1, max(0, progress)) * .pi) * (dx > 0 ? -1.0 : 1.0)
                return
                    view
                    .scaleEffect(1 - 0.5 * max(0, left))
                    .rotationEffect(.degrees(left * (dx > 0 ? 16 : -16) + swing * 5))
                    .offset(x: dx * left + swing * 22, y: (source.y - slot.midY) * left)
                    .blur(radius: 9 * max(0, left) * max(0, left))
                    .opacity(still ? min(1, max(0, progress)) : min(1, max(0, progress * 7)))
            }
    }
}

enum ComposerSpace {
    nonisolated static let name = "composer"
}
