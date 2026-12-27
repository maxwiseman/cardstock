#if os(iOS)
    import CardKit
    import SwiftUI
    import UIKit

    /// Attach once to the session so tapping the page, using a button, and
    /// pressing Return all give the same feedback, even across sheets.
    struct StudyHaptics: ViewModifier {
        let session: StudySession
        @AppStorage("answerHaptics") private var enabled = true
        @State private var delivered: StudyInteraction?

        func body(content: Content) -> some View {
            let interaction = session.interaction
            let submitted = session.submittedAt
            content
                .sensoryFeedback(trigger: submitted) {
                    enabled && submitted != nil ? .impact(weight: .light, intensity: 0.75) : nil
                }
                .task(id: interaction) {
                    guard enabled, let interaction, delivered != interaction else { return }
                    // An exact match can arrive in the same frame as the submit tap.
                    // Separate the pulses without delaying grading or presentation.
                    if case .judgment = interaction.kind, let submitted {
                        let earliest = submitted.advanced(by: .milliseconds(150))
                        if earliest > .now {
                            do { try await Task.sleep(until: earliest, clock: .continuous) } catch { return }
                        }
                        guard session.assessment != nil else { return }
                    }
                    guard !Task.isCancelled, interaction == session.interaction else { return }
                    delivered = interaction
                }
                .sensoryFeedback(trigger: delivered) {
                    guard enabled, let delivered else { return nil }
                    return feedback(for: delivered.kind)
                }
        }

        private func feedback(for kind: StudyInteraction.Kind) -> SensoryFeedback {
            switch kind {
            case .skip: .selection
            case .reveal, .judgment(.selfCheck): .impact(flexibility: .soft, intensity: 0.8)
            case .judgment(.close): .warning
            case .judgment(.correct), .answer(true): .success
            case .judgment(.missed), .answer(false): .error
            case .rating(.again): .impact(weight: .heavy, intensity: 0.9)
            case .rating(.hard): .impact(weight: .medium, intensity: 0.9)
            case .rating(.good): .impact(weight: .light, intensity: 1)
            case .rating(.easy): .impact(weight: .light, intensity: 0.55)
            }
        }
    }

    /// The answer field belongs to the keyboard-safe layout. Keep the actions
    /// at the bottom of the device, so the software keyboard can cover them.
    struct WritingArea<Prompt: View>: View {
        @Environment(\.colorScheme) private var scheme
        @Environment(\.verticalSizeClass) private var vertical
        @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
        @Binding var text: String
        @Binding var focus: Bool
        let theme: Theme
        let checking: Bool
        let skip: () -> Void
        let check: () -> Void
        let selfCheck: () -> Void
        let prompt: Prompt
        @State private var restingHeight: CGFloat = 0
        @State private var actionsHeight: CGFloat = 88

        private var blank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        private var canSend: Bool { !checking && !blank }
        private var dark: Bool { scheme == .dark }
        private var ink: Color { dark ? theme.paper : theme.ink }

        var body: some View {
            ZStack(alignment: .bottom) {
                GeometryReader { visible in
                    let covered = max(0, restingHeight - visible.size.height)
                    VStack(spacing: 0) {
                        prompt
                        composer
                            .frame(maxWidth: 640)
                            .padding(.horizontal, 18)
                            .padding(.bottom, max(8, actionsHeight - covered))
                    }
                }
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    actions
                        .frame(maxWidth: 640)
                        .padding(.horizontal, 18)
                        .padding(.top, 12).padding(.bottom, 16)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            actionsHeight = $0
                        }
                }
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    restingHeight = $0
                }
                .ignoresSafeArea(.keyboard, edges: .bottom)
            }
        }

        private var composer: some View {
            HStack(alignment: .bottom, spacing: 4) {
                AnswerInput(
                    text: $text, focus: $focus, lineLimit: vertical == .compact ? 2 : 4,
                    submit: { if canSend { check() } }
                )
                .disabled(checking)
                .frame(minHeight: 24)
                .overlay(alignment: .leading) {
                    if text.isEmpty {
                        Text("Type your answer").foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .padding(.vertical, 10)
                .padding(.leading, 14)
                if focus {
                    Button {
                        if canSend { check() }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 34, weight: .medium))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(dark ? theme.ink : Color.white, canSend ? ink : Color.secondary)
                            .frame(width: 44, height: 44).contentShape(Circle())
                    }
                    .accessibilityLabel("Send answer")
                    .buttonStyle(.plain).disabled(!canSend)
                } else {
                    Color.clear.frame(width: 10, height: 1)
                }
            }
            .padding(6)
            .contentShape(.rect(cornerRadius: 28))
            .background {
                Color.clear.contentShape(.rect(cornerRadius: 28))
                    .onTapGesture { if !checking { focus = true } }
            }
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
        }

        private var actions: some View {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 12) {
                    Button(action: checking ? selfCheck : skip) {
                        Text(checking ? "Self-check" : "Skip")
                            .foregroundStyle(ink).font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 60)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(reduceTransparency ? .regular.interactive() : .clear.interactive(), in: .capsule)
                    .accessibilityHint(
                        checking ? "Compare with the reference" : "Leave this ungraded and retry at the end")
                    if checking {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Checking…").font(.headline)
                        }.frame(maxWidth: .infinity, minHeight: 60)
                            .glassEffect(.regular, in: .capsule)
                    } else {
                        StudyPrimaryButton(title: "Check", theme: theme, action: check)
                            .disabled(!canSend)
                    }
                }
            }
        }
    }

    /// A multiline SwiftUI TextField inserts a newline even with a Done key.
    /// Intercept the key at the edit boundary, preserving pasted paragraphs
    /// and letting an input method finish composing marked text normally.
    private struct AnswerInput: UIViewRepresentable {
        @Binding var text: String
        @Binding var focus: Bool
        let lineLimit: Int
        let submit: () -> Void

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        func makeUIView(context: Context) -> UITextView {
            let view = UITextView()
            view.delegate = context.coordinator
            view.textContainerInset = .zero
            view.textContainer.lineFragmentPadding = 0
            view.backgroundColor = .clear
            view.textColor = .label
            view.font = .preferredFont(forTextStyle: .body)
            view.adjustsFontForContentSizeCategory = true
            view.autocorrectionType = .no
            view.autocapitalizationType = .none
            view.smartQuotesType = .no
            view.smartDashesType = .no
            view.returnKeyType = .done
            view.enablesReturnKeyAutomatically = true
            view.accessibilityLabel = "Your answer"
            return view
        }

        func updateUIView(_ view: UITextView, context: Context) {
            context.coordinator.input = self
            view.isEditable = context.environment.isEnabled
            if view.markedTextRange == nil, view.text != text { view.text = text }
            if view.isFirstResponder != focus {
                if focus { view.becomeFirstResponder() } else { view.resignFirstResponder() }
            }
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
            guard let width = proposal.width, width > 0, width.isFinite else { return nil }
            let line = ceil(uiView.font?.lineHeight ?? 21)
            let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            return CGSize(width: width, height: min(line * CGFloat(lineLimit), max(line, ceil(size.height))))
        }

        final class Coordinator: NSObject, UITextViewDelegate {
            var input: AnswerInput
            init(_ input: AnswerInput) { self.input = input }

            func textViewDidBeginEditing(_ textView: UITextView) {
                if !input.focus { input.focus = true }
            }
            func textViewDidEndEditing(_ textView: UITextView) {
                if input.focus { input.focus = false }
            }
            func textViewDidChange(_ textView: UITextView) { input.text = textView.text }

            func textView(
                _ textView: UITextView, shouldChangeTextInRanges ranges: [NSValue], replacementText text: String
            ) -> Bool {
                guard text == "\n", textView.markedTextRange == nil else { return true }
                input.submit()
                return false
            }
        }
    }

    struct StudyRatings: View {
        @Environment(\.dynamicTypeSize) private var typeSize
        let grades: [Grade]
        let interval: (Grade) -> String
        let advance: (Grade) -> Void

        var body: some View {
            let count = typeSize.isAccessibilitySize ? 2 : grades.count
            GlassEffectContainer(spacing: 4) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: count), spacing: 8) {
                    ForEach(grades, id: \.self) { grade in
                        Button {
                            advance(grade)
                        } label: {
                            VStack(spacing: 3) {
                                Text(grade.label).font(.callout.weight(.semibold))
                                Text(interval(grade)).font(.caption).foregroundStyle(.secondary)
                            }
                            .lineLimit(1).minimumScaleFactor(0.68)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .padding(.horizontal, 4).padding(.vertical, 9)
                            .contentShape(.rect(cornerRadius: 18))
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
                        .keyboardShortcut(KeyEquivalent(Character(String(grade.rawValue))), modifiers: [])
                    }
                }
            }
        }
    }

    struct ConfirmationButtons: View {
        @Environment(\.dynamicTypeSize) private var typeSize
        let secondary: LocalizedStringKey
        let primary: LocalizedStringKey
        let theme: Theme
        let alternate: () -> Void
        let confirm: () -> Void

        var body: some View {
            let layout =
                typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            GlassEffectContainer(spacing: 4) {
                layout {
                    Button(action: alternate) {
                        Text(secondary).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.extraLarge)
                    StudyPrimaryButton(title: primary, theme: theme, action: confirm)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }
#endif
