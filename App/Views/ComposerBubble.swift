import CardKit
import SwiftUI

/// The content of the glass panel at the top of the composer. It asks for a topic and takes
/// in the request. Then the glass gives way to the flat cover of the new deck.
///
/// The panel is drawn in two layers. Its glass shares a container with the request so the
/// two can merge, and a container draws everything else inside it underneath the glass.
struct ComposerBubble: View {
    let session: ComposerSession
    let unavailable: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// Rounder than a card while it is glass.
    fileprivate static func radius(_ stage: ComposerSession.Stage) -> CGFloat { stage == .showing ? 22 : 54 }

    private var theme: Theme? { session.stage == .showing ? session.draft?.theme : nil }

    var body: some View {
        let radius = Self.radius(session.stage)
        ZStack {
            if let theme {
                LinearGradient(
                    colors: [theme.paper.mix(with: .white, by: 0.22), theme.paper],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                .overlay {
                    let card = RoundedRectangle(cornerRadius: radius, style: .continuous)
                    card.strokeBorder(theme.ink.opacity(0.15), lineWidth: 0.6)
                    card.inset(by: 0.8).stroke(.white.opacity(0.48), lineWidth: 0.9)
                }
                .transition(.opacity)
            }
            GeometryReader { panes(height: $0.size.height) }
        }
        .modifier(Lens(radius: radius, strength: session.stage == .showing || reduceTransparency ? 0 : 0.44))
        .overlay {
            if session.stage == .writing {
                RimGlints(radius: radius, moving: !reduceMotion)
                    .clipShape(.rect(cornerRadius: radius, style: .continuous))
                    .transition(.opacity.animation(.smooth(duration: 0.9)))
            }
        }
        .modifier(Squeeze(trigger: reduceMotion ? 0 : session.deals))
        .accessibilityElement(children: .combine)
        // Compiling on first use would stall the first transition.
        .task { try? await Lens(radius: radius, strength: 1).shader.compile(as: .layerEffect) }
    }

    @ViewBuilder private func panes(height: CGFloat) -> some View {
        switch session.stage {
        case .asking:
            AskingPane(unavailable: unavailable)
                .transition(pane(.identity, .above(height)))
        case .writing:
            Text(session.request)
                .font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                .lineLimit(5).minimumScaleFactor(0.7)
                .padding(.horizontal, 30)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("Writing cards for \(session.request)")
                // Wait for the capsule to reach the glass.
                .transition(pane(.below(height), .burst, delay: 0.2))
        case .showing:
            if let draft = session.draft {
                CoverPane(draft: draft, count: session.dealt.count, working: session.writing)
                    .transition(pane(.seed, .above(height)))
            }
        }
    }

    private func pane(_ entry: PaneTransition.Pose, _ exit: PaneTransition.Pose, delay: Double = 0) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: AnyTransition(PaneTransition(entry: entry, exit: exit))
                .animation(.smooth(duration: 0.55).delay(delay)),
            removal: AnyTransition(PaneTransition(entry: entry, exit: exit)).animation(.smooth(duration: 0.45)))
    }
}

/// Animatable so the glass can relax into a flat card.
private struct Lens: ViewModifier, Animatable {
    var radius: CGFloat
    var strength: Double

    var animatableData: AnimatablePair<CGFloat, Double> {
        get { AnimatablePair(radius, strength) }
        set { (radius, strength) = (newValue.first, newValue.second) }
    }

    var shader: Shader {
        ShaderLibrary.bubbleLens(
            .boundingRect, .float(radius), .float(min(40, radius * 0.74)), .float(strength))
    }

    func body(content: Content) -> some View {
        content
            .layerEffect(shader, maxSampleOffset: CGSize(width: 48, height: 48), isEnabled: strength > 0)
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
    }
}

extension Glass {
    /// Clear glass lifts a black page to gray. The tint keeps it see-through.
    static var composer: Glass { .clear.tint(.black.opacity(0.5)) }
}

struct BubbleGlass: View {
    let session: ComposerSession
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color.clear
            .glassEffect(
                scheme == .dark ? .composer : .clear,
                in: .rect(cornerRadius: ComposerBubble.radius(session.stage), style: .continuous)
            )
            .opacity(session.stage == .showing ? 0 : 1)
            .modifier(Squeeze(trigger: reduceMotion ? 0 : session.deals))
    }
}

/// A small squeeze as each card leaves.
private struct Squeeze: ViewModifier {
    let trigger: Int

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: CGSize(width: 1, height: 1), trigger: trigger) { view, scale in
            view.scaleEffect(x: scale.width, y: scale.height, anchor: .top)
        } keyframes: { _ in
            KeyframeTrack(\.width) {
                CubicKeyframe(0.988, duration: 0.09)
                SpringKeyframe(1, duration: 0.4, spring: .bouncy)
            }
            KeyframeTrack(\.height) {
                CubicKeyframe(1.024, duration: 0.09)
                SpringKeyframe(1, duration: 0.4, spring: .bouncy)
            }
        }
    }
}

/// Moves bubble content through the lens at the rim.
private struct PaneTransition: Transition {
    struct Pose {
        var y: CGFloat = 0
        var scale = CGSize(width: 1, height: 1)
        var blur: CGFloat = 0
        var opacity = 1.0

        static let identity = Pose()
        /// Rises from the bottom rim, where the request entered.
        static func below(_ height: CGFloat) -> Pose { Pose(y: height * 0.55, blur: 9, opacity: 0) }
        static func above(_ height: CGFloat) -> Pose { Pose(y: -height * 0.5, blur: 9, opacity: 0) }
        /// Spreads into the sides of the glass.
        static let burst = Pose(scale: CGSize(width: 1.55, height: 1.12), blur: 12, opacity: 0)
        static let seed = Pose(scale: CGSize(width: 0.45, height: 0.45), blur: 12, opacity: 0)
    }

    let entry: Pose
    let exit: Pose

    func body(content: Content, phase: TransitionPhase) -> some View {
        let pose =
            switch phase {
            case .willAppear: entry
            case .identity: Pose.identity
            case .didDisappear: exit
            }
        content
            .scaleEffect(pose.scale)
            .blur(radius: pose.blur)
            .opacity(pose.opacity)
            .offset(y: pose.y)
    }
}

private struct AskingPane: View {
    let unavailable: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index = 0
    private static let examples = [
        "The bones of the hand", "Basic Italian for ordering coffee", "Causes of the French Revolution",
        "Derivative rules for calculus", "Eight cards on the planets",
    ]

    var body: some View {
        VStack(spacing: 14) {
            Text(unavailable ?? "What do you want to learn?")
                .font(.title2.weight(.semibold))
            Group {
                if unavailable != nil {
                    Text(
                        "Cardstock writes decks with Apple Intelligence on this device. You can still make a deck yourself or import one."
                    )
                } else {
                    Text("“\(Self.examples[index])”").id(index)
                        .transition(reduceMotion ? .opacity : AnyTransition(.blurReplace))
                        .accessibilityLabel("For example, \(Self.examples[0])")
                }
            }
            .font(.callout.weight(.medium)).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3.2)) } catch { return }
                withAnimation(.smooth(duration: 0.5)) { index = (index + 1) % Self.examples.count }
            }
        }
    }
}

private struct CoverPane: View {
    let draft: DeckDraft
    let count: Int
    let working: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Spacer(minLength: 0)
            Text(draft.name)
                .font(.system(.title, design: .serif, weight: .medium)).kerning(-0.4)
                .lineLimit(2).minimumScaleFactor(0.7)
                .contentTransition(.opacity)
                .frame(maxWidth: 225, alignment: .leading)
            HStack(spacing: 6) {
                Text("\(count) \(count == 1 ? "card" : "cards")")
                    .monospacedDigit().contentTransition(.numericText(value: Double(count)))
                if working {
                    Text("· Writing…").transition(.opacity)
                }
            }
            .font(.callout.weight(.medium)).opacity(0.72)
        }
        .foregroundStyle(draft.theme.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(20)
        .background(alignment: .topTrailing) {
            DeckIllustration(theme: draft.theme, icon: draft.icon, croppedCover: true)
                .frame(width: 226, height: 226).offset(x: 54, y: -56)
        }
        .animation(.smooth(duration: 0.3), value: count)
        .animation(.smooth(duration: 0.3), value: working)
    }
}

/// A few faint glints that drift along the rim while the model works.
private struct RimGlints: View {
    let radius: CGFloat
    let moving: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var start = Date.now

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving)) { timeline in
            Rectangle().fill(.white)
                .colorEffect(
                    ShaderLibrary.rimGlints(
                        .boundingRect, .float(radius), .float(timeline.date.timeIntervalSince(start)),
                        .float(scheme == .dark ? 1 : 0)))
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
