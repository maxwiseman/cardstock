import CardKit
import SwiftUI

struct QuizResponses: View {
    @State private var choicesHeight: CGFloat = 0
    let choices: [String]
    let verdict: StudyVerdict?
    let anchored: Bool
    let showingPanel: Bool
    let choose: (String) -> Void
    let advance: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            if let verdict {
                if showingPanel {
                    Color.clear.frame(height: choicesHeight)
                } else {
                    VStack(spacing: 17) {
                        AnswerFeedbackBody(verdict: verdict)
                        StudyPrimaryButton(title: "Continue", theme: verdict.theme, action: advance)
                            .keyboardShortcut(.space, modifiers: [])
                    }
                    .padding(20)
                    .glassEffect(.regular, in: .rect(cornerRadius: 30))
                    .padding([.horizontal, .bottom], 12)
                }
            } else {
                GlassEffectContainer(spacing: 0) {
                    VStack(spacing: 10) {
                        ForEach(choices, id: \.self) { choice in
                            Button {
                                choose(choice)
                            } label: {
                                QuizOption(text: choice)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 18).padding(.bottom, 16)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    choicesHeight = $0
                }
                .transition(.opacity)
            }
        }
        // Keep the question still without leaving hidden, focusable controls.
        .frame(minHeight: anchored && verdict != nil ? choicesHeight : nil, alignment: .bottom)
    }
}

private struct QuizOption: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    let text: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        MathText(text, size: 18).font(.body.weight(.medium))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 19).padding(.vertical, 14)
            .frame(minHeight: 56)
            .foregroundStyle(.primary)
            .background {
                if reduceTransparency { shape.fill(scheme == .dark ? Color(hex: 0x303036) : .white) }
            }
            .glassEffect(reduceTransparency ? .identity : .regular.interactive(), in: shape)
            .contentShape(shape)
    }
}

/// Keep feedback tied to the attempt that opened the sheet. The queue can
/// advance independently when the clock runs out in a timed test.
struct StudyVerdict: Identifiable {
    let id: String
    let selected: String
    let solution: String
    let selectedExplanation: String?
    let solutionExplanation: String?
    let assisted: Bool
    let theme: Theme
    let assessment: WrittenAssessment?
    let outcome: WrittenAssessment.Outcome

    var correct: Bool { outcome == .correct }
    var selfGraded: Bool { outcome == .close || outcome == .selfCheck }
    var verdictColor: Color {
        switch outcome {
        case .correct: .green
        case .missed: .red
        case .close: .orange
        case .selfCheck: .primary
        }
    }

    init?(session: StudySession, theme: Theme) {
        guard session.revealed, let card = session.current?.card else { return nil }
        id = card.id
        solution = session.solution
        assessment = session.assessment
        if let assessment = session.assessment {
            selected = session.response
            outcome = selected.isEmpty ? .selfCheck : assessment.outcome
        } else if let choice = session.selected {
            selected = choice
            outcome = choice == solution ? .correct : .missed
        } else {
            return nil
        }
        assisted = session.assisted
        self.theme = theme
        let authored = session.problem == nil ? card.explanation(forAnswer: solution) : nil
        solutionExplanation = session.problem?.explanation ?? authored
        let reason = outcome == .missed ? card.explanation(forAnswer: selected) : nil
        if let assessment, session.problem == nil, !selected.isEmpty,
            assessment.source != .direct || outcome != .correct
        {
            selectedExplanation = reason ?? assessment.explanation
        } else {
            selectedExplanation = reason
        }
    }
}

#if os(iOS)
    struct StudyResultSheet: View {
        let verdict: StudyVerdict
        let maximumHeight: CGFloat
        @Binding var coveredHeight: CGFloat
        let checking: Bool
        let retry: () -> Void
        let advance: (Grade?) -> Void
        @State private var feedbackHeight: CGFloat?
        @State private var buttonHeight: CGFloat = 60
        @State private var bottomInset: CGFloat = 0
        private let inset: CGFloat = 20
        private let gap: CGFloat = 17

        private var detent: PresentationDetent {
            let content = feedbackHeight ?? (verdict.correct ? 72 : 155)
            let ideal = content + buttonHeight + gap + 2 * inset - bottomInset
            return .height(min(maximumHeight, ceil(ideal)))
        }

        var body: some View {
            GeometryReader { area in
                VStack(spacing: gap) {
                    ScrollView {
                        VStack(spacing: 12) {
                            AnswerFeedbackBody(verdict: verdict)
                            if let assessment = verdict.assessment {
                                gradingOptions(assessment)
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            feedbackHeight = $0
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    actions
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            buttonHeight = $0
                        }
                }
                // Detent heights exclude the home indicator. Lay the glass button
                // inside the full sheet with equal side and bottom insets.
                .padding(inset)
                .ignoresSafeArea(.container, edges: .bottom)
                .onChange(of: area.safeAreaInsets.bottom, initial: true) { bottomInset = area.safeAreaInsets.bottom }
                .onChange(of: area.size.height + area.safeAreaInsets.bottom, initial: true) {
                    coveredHeight = area.size.height + area.safeAreaInsets.bottom
                }
            }
            .presentationDetents([detent])
            .presentationDragIndicator(.hidden)
            .presentationBackgroundInteraction(.enabled)
            .interactiveDismissDisabled()
        }

        @ViewBuilder private var actions: some View {
            if verdict.selfGraded {
                ConfirmationButtons(
                    secondary: "Missed", primary: "Got It", theme: verdict.theme,
                    alternate: { advance(.again) }, confirm: { advance(.good) })
            } else {
                StudyPrimaryButton(title: "Continue", theme: verdict.theme) {
                    advance(verdict.assessment == nil ? nil : verdict.correct ? .good : .again)
                }
                .keyboardShortcut(.space, modifiers: [])
            }
        }

        @ViewBuilder private func gradingOptions(_ assessment: WrittenAssessment) -> some View {
            if !verdict.selected.isEmpty {
                HStack {
                    Text(assessment.source.rawValue).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if !verdict.selfGraded {
                        Button(verdict.correct ? "Mark Missed" : "Mark Correct") {
                            advance(verdict.correct ? .again : .good)
                        }
                    } else if assessment.canRetry {
                        if checking { ProgressView().controlSize(.small) } else { Button("Retry Check", action: retry) }
                    }
                }
                .font(.subheadline.weight(.medium))
                .buttonStyle(.borderless)
                .padding(.horizontal, 5)
            }
        }
    }
#endif

private struct AnswerFeedbackBody: View {
    @AccessibilityFocusState private var announcing: Bool
    let verdict: StudyVerdict

    private var title: String {
        switch verdict.outcome {
        case .correct: "Correct"
        case .missed: "Incorrect"
        case .close: "Almost"
        case .selfCheck: "Check your answer"
        }
    }

    private var symbol: String {
        switch verdict.outcome {
        case .correct: "checkmark.circle.fill"
        case .missed: "xmark.circle.fill"
        case .close: "circle.lefthalf.filled"
        case .selfCheck: "rectangle.on.rectangle"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: symbol)
                .font(.title2.bold())
                .foregroundStyle(verdict.verdictColor)
                .frame(maxWidth: .infinity, alignment: .center)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($announcing)
            answer(
                verdict.correct ? nil : verdict.selfGraded ? "Reference answer" : "Correct answer",
                text: verdict.solution, explanation: verdict.solutionExplanation, color: .green)
            if !verdict.selected.isEmpty
                && (!verdict.correct || (verdict.assessment?.source == .model && verdict.selected != verdict.solution))
            {
                Divider()
                answer(
                    "Your answer", text: verdict.selected, explanation: verdict.selectedExplanation,
                    color: verdict.verdictColor)
            }
            if verdict.assisted {
                Text("Hint used · Saved for another try").font(.subheadline).foregroundStyle(.primary.opacity(0.72))
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 5).padding(.vertical, 2)
        .onAppear { announcing = true }
    }

    private func answer(_ title: LocalizedStringKey?, text: String, explanation: String?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title { Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(color) }
            MathText(text, size: 18).font(.body.weight(.medium))
            if let explanation {
                MathText(explanation, size: 15).font(.subheadline).foregroundStyle(.primary.opacity(0.72))
                    .padding(.top, 1)
            }
        }
        .textSelection(.enabled)
        .accessibilityElement(children: .combine)
    }
}

struct StudyPrimaryButton: View {
    @Environment(\.colorScheme) private var scheme
    let title: LocalizedStringKey
    let theme: Theme
    let action: () -> Void

    var body: some View {
        let dark = scheme == .dark
        Button(action: action) {
            Text(title).font(.headline)
                .foregroundStyle(dark ? theme.ink : .white)
                .frame(maxWidth: .infinity, minHeight: 30)
        }
        .buttonStyle(.glassProminent).buttonBorderShape(.capsule)
        .tint(dark ? theme.paper : theme.accent.mix(with: theme.ink, by: 0.52))
        .controlSize(.extraLarge)
    }
}
