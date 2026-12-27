#if os(macOS)
    import CardKit
    import SwiftUI

    /// Size the stack against both axes so short windows still have room for cards.
    struct MacDeckLayout {
        let stackWidth: CGFloat
        var stackHeight: CGFloat { stackWidth / DeckStack.aspect }
        let margin: CGFloat

        init(size: CGSize) {
            stackWidth = min(352, max(192, min(size.width * 0.345, size.height * 0.46))).rounded()
            margin = min(40, max(20, size.width * 0.042)).rounded()
        }
    }

    struct MacDeckBackground: View {
        let theme: Theme
        @Environment(\.colorScheme) private var scheme
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let dark = scheme == .dark
            let high = contrast == .increased
            let base = dark
                ? theme.ink.mix(with: .black, by: high ? 0.70 : 0.36)
                : theme.paper.mix(with: .white, by: high ? 0.92 : 0.72)
            LinearGradient(
                colors: [base.mix(with: dark ? theme.accent : theme.paper, by: high ? 0.06 : 0.19), base],
                startPoint: .topLeading, endPoint: .bottom
            )
            .ignoresSafeArea()
            .backgroundExtensionEffect()
            .accessibilityHidden(true)
        }
    }

    struct MacDeckHeader: View {
        @Environment(Workspace.self) private var model
        @Environment(\.colorScheme) private var scheme
        @Environment(\.appearsActive) private var active
        let summary: DeckSummary
        let layout: MacDeckLayout
        let status: String
        let hasReady: Bool
        let hasCards: Bool
        let study: (StudyMode) -> Void

        private var deck: Deck { summary.deck }

        var body: some View {
            HStack(alignment: .bottom, spacing: layout.margin * 0.8) {
                Button { model.sheet = .deck(deck) } label: {
                    DeckStack(summary: summary)
                        .frame(width: layout.stackWidth, height: layout.stackHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(DeckStackButtonStyle())
                .accessibilityLabel("Edit Deck")
                .help("Edit deck name, cover and settings")
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(deck.name)
                            .font(.system(size: layout.stackHeight < 175 ? 23 : 28, weight: .bold))
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .accessibilityAddTraits(.isHeader)
                            .help(deck.name)
                        Text(status)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.74))
                            .lineLimit(1)
                            .help(status)
                    }
                    .frame(maxHeight: .infinity, alignment: .leading)
                    if summary.total == 0 {
                        Button("Add Card", systemImage: "plus") { model.newCard(in: deck) }
                            .controlSize(.large).buttonStyle(.borderedProminent)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            actions.controlSize(.large).fixedSize()
                            actions.controlSize(.regular).fixedSize()
                            actions.controlSize(.regular).labelStyle(.iconOnly).fixedSize()
                        }
                        .disabled(!hasCards)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: layout.stackHeight)
            }
            .padding(.horizontal, layout.margin)
            .padding(.top, 12)
            .padding(.bottom, layout.margin * 0.8)
        }

        private var actions: some View {
            HStack(spacing: 8) {
                let primary: StudyMode = hasReady ? .review : .practice
                Button { study(primary) } label: {
                    Label(primary.rawValue, systemImage: "play.fill")
                        .labelStyle(.titleAndIcon)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 8)
                        .foregroundStyle(active && hasCards ? (scheme == .dark ? Color.black : .white) : .primary)
                }
                .buttonStyle(.borderedProminent)
                .tint(scheme == .dark ? Color.white : deck.theme.ink)
                if hasReady {
                    Button("Practice", systemImage: "rectangle.on.rectangle") { study(.practice) }.help("Practice")
                }
                Button("Quiz", systemImage: "checklist") { study(.quiz) }.help("Quiz")
                Button("Write", systemImage: "pencil.line") { study(.write) }.help("Write")
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
    }
#endif
