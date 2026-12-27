import CardKit
import SwiftUI

/// Describe a deck, watch it being written, then ask for changes or add it.
struct DeckComposerView: View {
    @Environment(Workspace.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var session = ComposerSession()
    @State private var text = ""
    @State private var field = CGRect.zero
    @State private var stage = CGSize.zero
    @State private var scrolled: CGFloat = 0
    @State private var position = ScrollPosition(edge: .top)
    /// The request on its way from the field into the bubble.
    @State private var flight: Flight?
    @FocusState private var focused: Bool
    private let unavailable = SuggestionMethod.unavailableReason

    private struct Flight: Equatable {
        let id = UUID()
        let text: String
        let start: CGRect
        var arrived = false
    }

    private let top: CGFloat = 12
    /// The bubble has the shape of the flashcard it turns into.
    private var bubbleWidth: CGFloat { max(0, min(370, stage.width - 32)) }
    private var bubbleHeight: CGFloat { bubbleWidth / DeckStack.aspect }
    /// Fades the bubble as it scrolls up, before it reaches the title.
    private var presence: Double { 1 - min(1, max(0, (scrolled - 10) / 90)) }
    private var request: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool { !session.working && unavailable == nil && !request.isEmpty }

    var body: some View {
        EditorFrame(
            title: "New Deck", action: "Add Deck", disabled: !session.canAdd,
            hasChanges: session.working || session.draft != nil, returnSaves: request.isEmpty, save: save
        ) {
            ZStack(alignment: .top) {
                table
                GlassEffectContainer(spacing: 26) {
                    ZStack(alignment: .top) {
                        if let flight { capsule(flight) }
                        BubbleGlass(session: session)
                            .frame(width: bubbleWidth, height: bubbleHeight)
                            .offset(y: top - scrolled).opacity(presence)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .allowsHitTesting(false)
                ComposerBubble(session: session, unavailable: unavailable)
                    .frame(width: bubbleWidth, height: bubbleHeight)
                    .offset(y: top - scrolled).opacity(presence)
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Wider than the page, so it stays out of the layout.
            .background(alignment: .top) { glow }
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: {
                stage = $0
            }
            .coordinateSpace(.named(ComposerSpace.name))
            .animation(reduceMotion ? .smooth(duration: 0.25) : .smooth(duration: 0.62), value: session.stage)
            #if os(iOS)
                .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.55), trigger: session.deals)
            #endif
        }
        .onDisappear { session.stop() }
        #if os(macOS)
            .frame(width: 620, height: 700)
        #else
            .presentationBackground(scheme == .dark ? Color.black : Color(.systemBackground))
        #endif
    }

    private var glow: some View {
        // One dim light behind the lower half of the glass.
        let color = session.stage == .showing ? session.draft?.theme.accent : nil
        return RadialGradient(
            colors: [(color ?? Color(hex: 0x4263A8)).opacity(scheme == .dark ? 0.26 : 0.14), .clear],
            center: .center, startRadius: 0, endRadius: bubbleWidth * 0.52
        )
        .frame(width: bubbleWidth * 1.04, height: bubbleWidth * 1.04)
        .position(x: stage.width / 2, y: top - scrolled + bubbleHeight * 0.74)
        .opacity(presence)
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var table: some View {
        ScrollView {
            VStack(spacing: 16) {
                Color.clear.frame(height: top + bubbleHeight)
                if session.stage == .showing {
                    Text("Tap a card to see its answer. Apple Intelligence can make mistakes, so check each one.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12).transition(.opacity)
                }
                if let draft = session.draft {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 12)], spacing: 12) {
                        ForEach(Array(session.table.enumerated()), id: \.element.id) { index, card in
                            DealtCard(
                                card: card, number: index + 1, theme: draft.theme, icon: draft.icon,
                                dealt: session.dealt.contains(card.id),
                                source: CGPoint(x: stage.width / 2, y: top - scrolled + bubbleHeight * 0.6),
                                remove: session.canAdd && session.table.count > 1
                                    ? { withAnimation(.smooth(duration: 0.3)) { session.remove(card) } } : nil)
                        }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 20)
            .frame(maxWidth: 780).frame(maxWidth: .infinity)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) { controls }
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .scrollPosition($position)
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: CGFloat.self) {
            $0.contentOffset.y + $0.contentInsets.top
        } action: { _, offset in
            scrolled = offset
        }
    }

    private func capsule(_ flight: Flight) -> some View {
        Text(flight.text)
            .lineLimit(1).truncationMode(.tail)
            .padding(.horizontal, 18)
            .modifier(
                Launch(
                    progress: flight.arrived ? 1 : 0, start: flight.start, rim: top + bubbleHeight,
                    center: stage.width / 2, width: bubbleWidth * 0.6, glass: scheme == .dark ? .composer : .clear)
            )
            .accessibilityHidden(true)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if let issue = session.issue {
                Label(issue, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .glassEffect(.regular, in: .rect(cornerRadius: 18))
                    .transition(.opacity)
            }
            GlassEffectContainer(spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    if session.canUndo {
                        Button {
                            session.undo()
                        } label: {
                            Image(systemName: "arrow.uturn.backward").font(.body.weight(.semibold))
                                .frame(width: 50, height: 50).contentShape(.circle)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Undo")
                        .glassEffect(.regular.interactive(), in: .circle)
                        .help("Undo the last change")
                    }
                    input
                }
            }
        }
        .frame(maxWidth: 560)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .animation(.smooth(duration: 0.3), value: session.issue)
        .animation(.smooth(duration: 0.3), value: session.canUndo)
    }

    private var input: some View {
        HStack(alignment: .bottom, spacing: 6) {
            let hint = session.stage == .asking ? "Describe a deck" : "Describe a change"
            TextField(
                hint, text: $text, prompt: Text(hint).foregroundStyle(Color.primary.opacity(0.55)), axis: .vertical
            )
            .textFieldStyle(.plain).lineLimit(1...5)
            .focused($focused)
            .submitLabel(.send)
            .onSubmit(send)
            .disabled(unavailable != nil)
            .padding(.leading, 18).padding(.vertical, 14)
            // Mac text is shorter than the button beside it.
            .frame(minHeight: 50)
            Button {
                if session.working { session.stop() } else { send() }
            } label: {
                Image(systemName: session.working ? "stop.circle.fill" : "arrow.up.circle.fill")
                    .font(.system(size: 28)).symbolRenderingMode(.hierarchical)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 46, height: 50).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(session.working ? "Stop" : "Send")
            .disabled(!session.working && !canSend)
            .opacity(session.working || !request.isEmpty ? 1 : 0)
        }
        .frame(minHeight: 50)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 25))
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(ComposerSpace.name))
        } action: {
            field = $0
        }
        .onChange(of: text) { old, new in
            // A growing text field turns Return into a newline on iOS. Pasted notes keep theirs.
            if focused, new.count == old.count + 1, new.last == "\n", new.dropLast() == old {
                text = old
                send()
            }
        }
        .onAppear { if unavailable == nil { focused = true } }
    }

    private func send() {
        guard canSend else { return }
        let request = request
        text = ""
        #if os(iOS)
            focused = false
        #endif
        if scrolled > 1 { withAnimation(.smooth(duration: 0.35)) { position.scrollTo(edge: .top) } }
        if !reduceMotion {
            let launch = Flight(text: request, start: field)
            flight = launch
            Task {
                // Draw the capsule over the field once before it lifts off.
                try? await Task.sleep(for: .milliseconds(20))
                withAnimation(.smooth(duration: 0.5)) { flight?.arrived = true }
                try? await Task.sleep(for: .milliseconds(520))
                if flight?.id == launch.id { flight = nil }
            }
        }
        session.submit(request) { failed in if text.isEmpty { text = failed } }
    }

    private func save() {
        guard session.canAdd, let draft = session.draft else { return }
        do {
            let deck = try model.library.add(draft)
            model.refresh()
            model.sheet = nil
            model.navigate(.deck(deck.id))
        } catch { session.issue = error.localizedDescription }
    }
}

/// Carries the request from the field into the bubble. The capsule dissolves by as much as
/// has crossed the rim, so none of it is left once it is inside.
private struct Launch: ViewModifier, Animatable {
    var progress: Double
    let start: CGRect
    let rim: CGFloat
    let center: CGFloat
    /// Its width inside the bubble.
    let width: CGFloat
    let glass: Glass

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let height = min(52, start.height) + (40 - min(52, start.height)) * progress
        let x = start.midX + (center - start.midX) * progress
        let y = start.midY + (rim - 90 - start.midY) * progress
        let inside = min(1, max(0, (rim - y + height / 2) / height))
        content
            // The glass has its own opacity. Text on it needs this one too.
            .opacity(1 - inside).blur(radius: 6 * inside)
            .frame(width: start.width + (width - start.width) * progress, height: height, alignment: .leading)
            .glassEffect(glass, in: .capsule)
            .glassEffectTransition(.identity)
            .opacity(1 - inside)
            .position(x: x, y: y)
    }
}
