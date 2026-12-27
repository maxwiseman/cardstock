import CardKit
import SwiftUI

#if os(iOS)
    import PencilKit
#endif

extension View {
    @ViewBuilder
    func studyPresentation<Content: View>(
        item: Binding<StudySession?>, onDismiss: @escaping () -> Void,
        @ViewBuilder content: @escaping (StudySession) -> Content
    ) -> some View {
        #if os(iOS)
            fullScreenCover(item: item, onDismiss: onDismiss, content: content)
        #else
            sheet(item: item, onDismiss: onDismiss, content: content)
        #endif
    }
}

private enum StudyDetail: Identifiable {
    case history(Flashcard)
    case explain(Flashcard)
    #if os(iOS)
        case scratchpad
    #endif

    var id: String {
        switch self {
        case .history(let card): "history-" + card.id
        case .explain(let card): "explain-" + card.id
        #if os(iOS)
            case .scratchpad: "scratchpad"
        #endif
        }
    }
}

struct StudyView: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var issue: String?
    @State private var draft = ""
    @AppStorage("confidenceEnabled") private var confidenceEnabled = false
    @State private var detail: StudyDetail?
    @State private var panel: StudyVerdict?
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical
    @State private var expandDiagram = 0
    #if os(iOS)
        @State private var drawing = PKDrawing()
        @State private var maximumFeedbackHeight: CGFloat = 440
        @State private var coveredHeight: CGFloat = 0
    #endif
    @State private var grading: Task<Void, Never>?
    #if os(iOS)
        @State private var typing = false
    #else
        @FocusState private var typing: Bool
    #endif
    let session: StudySession
    var item: StudyItem? { session.current }
    var deck: Deck? { model.summary(item?.card.deckID ?? session.deckID ?? session.items.last?.card.deckID)?.deck }
    var theme: Theme { deck?.theme ?? .iris }

    #if os(macOS)
        private let hitArea: CGFloat = 26
        private let inlineSize: CGFloat = 25
    #else
        @ScaledMetric(relativeTo: .title) private var inlineSize: CGFloat = 30
    #endif

    private var hasChoices: Bool { item != nil && !session.choices.isEmpty }
    private var fullPage: Bool {
        #if os(iOS)
            true
        #else
            hasChoices
        #endif
    }

    private var studyInk: Color { colorScheme == .dark ? theme.paper.mix(with: .white, by: 0.55) : theme.ink }
    private var studyAccent: Color { colorScheme == .dark ? theme.paper : theme.ink }

    private func speakButton(_ item: StudyItem) -> some View {
        SpeakButton(
            text: session.revealed ? session.solution : session.prompt,
            side: session.revealed ? "answer" : "question",
            language: session.revealed ? deck?.backLanguage : deck?.frontLanguage,
            examples: session.items.lazy.filter { $0.card.deckID == item.card.deckID }
                .prefix(12).map { session.revealed ? $0.card.back : $0.card.front },
            studyCardID: item.id
        )
    }

    @ViewBuilder private var studyPage: some View {
        #if os(iOS)
            NavigationStack {
                studyContent
                    .navigationTitle(session.mode.rawValue)
                    .navigationSubtitle(item == nil ? "" : "\(session.index + 1) of \(session.items.count)")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbarBackground(.hidden, for: .navigationBar)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("End session", systemImage: "xmark") { dismiss() }
                                .keyboardShortcut(.cancelAction)
                        }
                        if let deadline = session.deadline {
                            ToolbarItem(placement: .principal) {
                                VStack(spacing: 0) {
                                    Text(timerInterval: min(.now, deadline)...deadline, countsDown: true)
                                        .monospacedDigit().font(.headline).frame(width: 90)
                                    Text("\(session.index + 1) of \(session.items.count)")
                                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                }
                                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                            }
                        }
                        if let item {
                            ToolbarItemGroup(placement: .topBarTrailing) {
                                speakButton(item)
                                studyMenu(item.card)
                            }
                        }
                    }
            }
        #else
            studyContent
        #endif
    }

    private var studyContent: some View {
        VStack(spacing: 0) {
            #if os(macOS)
                HStack(spacing: 12) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark").font(.body.weight(.medium))
                            .foregroundStyle(.secondary).frame(width: hitArea, height: hitArea).contentShape(
                                Rectangle())
                    }
                    .buttonStyle(.plain).help("End session").accessibilityLabel("End session").keyboardShortcut(
                        .cancelAction)
                    if let deadline = session.deadline {
                        Text(timerInterval: min(.now, deadline)...deadline, countsDown: true)
                            .monospacedDigit().font(.headline).frame(width: 74, alignment: .leading)
                    } else {
                        Text(session.mode.rawValue).font(.headline)
                    }
                    Spacer()
                    if let item {
                        Text("\(session.index + 1) of \(session.items.count)").monospacedDigit().foregroundStyle(
                            .secondary)
                        speakButton(item)
                            .foregroundStyle(.secondary)
                        studyMenu(item.card)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            #else
                Color.clear.frame(height: 9)
            #endif
            SessionProgress(
                index: session.index, count: session.items.count, answered: session.revealed,
                tint: fullPage ? studyAccent : theme.accent
            )
            .padding(.horizontal, 22)
            if let item {
                if fullPage {
                    studyContext
                        .padding(.horizontal, 20).padding(.top, 12)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                }
                if hasChoices {
                    quizFace(item)
                        .id(item.id)
                        .transition(.opacity)
                } else {
                    #if os(iOS)
                        mobileStudy(item)
                    #else
                        VStack(spacing: session.mode == .write ? 12 : 18) {
                            studyContext
                            face(item)
                                .id(item.id)
                                .transition(
                                    .asymmetric(
                                        insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .move(edge: .leading).combined(with: .opacity)))
                            if session.mode == .write { writingControls } else { controls }
                        }
                        .padding(22)
                    #endif
                }
            } else {
                completion
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(fullPage && item != nil ? studyAccent : Color.accentColor)
        .background {
            if fullPage { StudyPaper(theme: theme, icon: deck?.coverIcon).ignoresSafeArea() }
        }
    }

    var body: some View {
        studyPage
            #if os(iOS)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: { height in
                    maximumFeedbackHeight = max(250, height * 0.52)
                }
                .modifier(StudyHaptics(session: session))
            #endif
            .task(id: session.deadline) {
                while !Task.isCancelled, let deadline = session.deadline {
                    if session.expireIfNeeded() {
                        grading?.cancel()
                        grading = nil
                        typing = false
                        model.refresh()
                        return
                    }
                    do { try await Task.sleep(for: .seconds(max(0.05, min(1, deadline.timeIntervalSinceNow)))) } catch {
                        return
                    }
                }
            }
            // A toolbar action belongs to the frontmost presentation. Presenting
            // from behind a result would queue it until the learner had advanced.
            .sheet(item: panel == nil ? $detail : .constant(nil), content: studyDetail)
            #if os(iOS)
                .sheet(item: $panel) { verdict in
                    StudyResultSheet(
                        verdict: panel ?? verdict, maximumHeight: maximumFeedbackHeight,
                        coveredHeight: $coveredHeight, checking: grading != nil, retry: { check() },
                        advance: { grade in
                            guard session.current?.id == verdict.id else { return }
                            advance(grade)
                        }
                    )
                    .sheet(item: $detail, content: studyDetail)
                }
            #endif
            .onChange(of: item?.id) {
                panel = nil
                detail = nil
                #if os(iOS)
                    typing = false
                    coveredHeight = 0
                    drawing = PKDrawing()
                #endif
            }
            .onDisappear { grading?.cancel() }
            .alert("Couldn’t Save Result", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } }))
        {
            Button("OK") {}
        } message: {
            Text(issue ?? "")
        }
        #if os(macOS)
            .frame(width: 690, height: 570)
        #endif
    }

    @ViewBuilder private func studyDetail(_ detail: StudyDetail) -> some View {
        switch detail {
        case .history(let card): CardHistoryView(card: card, example: session.problem(for: card.id))
        case .explain(let card): ExplainView(card: card)
        #if os(iOS)
            case .scratchpad: Scratchpad(prompt: session.prompt, drawing: $drawing)
        #endif
        }
    }

    private func studyMenu(_ card: Flashcard) -> some View {
        Menu {
            Button(starred ? "Unstar" : "Star", systemImage: starred ? "star.slash" : "star") { model.toggleStar(card) }
            #if os(iOS)
                Button("Scratchpad", systemImage: "pencil.and.scribble") { detail = .scratchpad }
                if session.mode == .write && !session.revealed && grading == nil {
                    Button("Show Answer", systemImage: "eye") { check(allowModel: false) }
                }
            #endif
            if let item, session.deadline == nil {
                if session.revealed || session.mode == .practice {
                    Button("Explain It Back", systemImage: "text.bubble") {
                        var value = item.card
                        value.front = session.prompt
                        value.back = session.solution
                        detail = .explain(value)
                    }
                }
                if session.revealed {
                    Button("Card History & Notes", systemImage: "clock.arrow.circlepath") { detail = .history(card) }
                }
                if session.mode != .practice {
                    Toggle("Rate Confidence", isOn: $confidenceEnabled)
                }
            }
        } label: {
            #if os(iOS)
                Image(systemName: starred ? "star.fill" : "ellipsis")
            #else
                Image(systemName: starred ? "star.circle.fill" : "ellipsis.circle")
                    .font(.title3).frame(width: hitArea, height: hitArea).contentShape(Rectangle())
            #endif
        }
        #if os(macOS)
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        #endif
        .accessibilityLabel("Study Options")
    }

    private var studyContext: some View {
        let revealed = session.revealed
        return HStack(spacing: 10) {
            if session.deadline != nil {
                Text(
                    session.isBlank
                        ? "Fill in the blank" : (session.mode == .quiz ? "Multiple choice" : "Written answer"))
            } else if session.assisted && revealed && !hasChoices && session.mode != .practice {
                Text(session.mode == .review ? "Used a hint · Hard or Again" : "Used a hint · Try again unassisted")
                    .font(.subheadline)
            } else {
                Text([deck?.name, session.category].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .lineLimit(1)
            }
            if !revealed && session.deadline == nil {
                if !session.hints.isEmpty && session.hintsUsed < session.hints.count {
                    Spacer(minLength: 0)
                    Button(session.hintsUsed == 0 ? "Hint" : "Next Hint", systemImage: "lightbulb") { session.hint() }
                        .buttonStyle(.borderless).font(.callout)
                }
                if confidenceEnabled && session.mode != .practice && !session.assisted {
                    Spacer(minLength: 0)
                    Menu {
                        ForEach(Confidence.allCases, id: \.self) { rating in
                            Button(rating.title) { session.rateConfidence(rating) }
                        }
                        if session.confidence != nil { Button("Clear") { session.rateConfidence(nil) } }
                    } label: {
                        Text(session.confidence?.title ?? "Confidence")
                    }.font(.callout).fixedSize()
                }
            }
        }.font(.headline).foregroundStyle(.secondary)
    }

    private var starred: Bool {
        _ = model.revision
        guard let item else { return false }
        return (try? model.library.card(item.id).starred) ?? item.card.starred
    }

    // The choices are anchored controls. Fall back to a single scrollable
    // page if long translations or large type leave too little prompt space.
    private func quizFace(_ item: StudyItem) -> some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: 8) {
                GeometryReader { area in
                    ScrollView {
                        question(item, answer: false, available: area.size)
                            .padding(.horizontal, 26).padding(.vertical, 16)
                            .frame(maxWidth: .infinity, minHeight: area.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                .frame(minHeight: 145)
                .overlay(alignment: .topTrailing) { enlargeButton(item) }
                quizResponses(anchored: true).fixedSize(horizontal: false, vertical: true)
            }
            GeometryReader { area in
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 8) {
                            Spacer(minLength: 0)
                            question(item, answer: false, available: area.size)
                                .padding(.horizontal, 26).padding(.vertical, 16)
                                .frame(maxWidth: .infinity, minHeight: 145)
                                .overlay(alignment: .topTrailing) { enlargeButton(item) }
                            Spacer(minLength: 0)
                            quizResponses(anchored: false).id("verdict")
                        }
                        .frame(minHeight: area.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .onChange(of: session.selected, initial: true) {
                        if session.selected != nil { scroll.scrollTo("verdict", anchor: .top) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func enlargeButton(_ item: StudyItem) -> some View {
        if item.card.occlusion != nil {
            Button {
                expandDiagram += 1
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.callout.weight(.medium)).foregroundStyle(fullPage ? studyInk : theme.ink)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Enlarge Diagram").help("Enlarge Diagram")
            .padding(3)
        }
    }

    private func question(_ item: StudyItem, answer: Bool, available: CGSize) -> some View {
        let card = item.card
        let image = answer ? card.backImage : card.frontImage
        let audio = answer ? card.backAudio : card.frontAudio
        let ink = fullPage ? studyInk : theme.ink
        return VStack(spacing: 15) {
            if !fullPage {
                Text(answer ? "ANSWER" : "QUESTION")
                    .font(.caption.bold()).tracking(1.5).foregroundStyle(ink.opacity(0.65))
            }
            if answer && !session.prompt.isEmpty {
                MathText(session.prompt, size: 15, centered: true)
                    .font(.callout).foregroundStyle(ink.opacity(0.8)).lineLimit(3)
            }
            let large = fullPage && !answer && session.prompt.count < 55 && image == nil
            MathText(
                answer ? session.solution : session.prompt, size: large ? 32 : 28,
                inlineSize: large ? inlineSize * 1.15 : inlineSize, centered: true
            )
            .font(.system(large ? .largeTitle : .title, design: .serif, weight: .medium))
            .foregroundStyle(ink)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if answer, session.problem == nil, let explanation = card.explanation(forAnswer: session.solution) {
                MathText(explanation, size: 16, centered: true).font(.callout)
                    .foregroundStyle(ink.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let mask = card.occlusion, let image, let data = try? model.library.media(image) {
                MaskedPicture(
                    data: data, mask: mask, revealed: session.revealed,
                    maximumHeight: max(120, available.height - (hasChoices ? 90 : answer ? 168 : 138)),
                    availableWidth: max(1, available.width - (session.mode == .write ? 36 : 52)),
                    expandRequest: expandDiagram)
            } else {
                AttachmentView(
                    image: image.flatMap { try? model.library.media($0) },
                    audio: audio.flatMap { try? model.library.media($0) })
            }
            if !answer && session.assisted {
                VStack(spacing: 5) {
                    ForEach(0..<session.hintsUsed, id: \.self) { i in
                        Text(session.hints[i]).font(.callout)
                    }
                    if session.mode != .practice && !session.revealed {
                        Text(
                            session.mode == .review
                                ? "Assisted review · Maximum grade is Hard"
                                : "Assisted answer · Saved for another try"
                        ).font(.caption)
                    }
                }.foregroundStyle(ink)
            }
            if answer || hasChoices, session.deadline == nil, let source = card.source {
                CardSource(text: source).foregroundStyle(ink)
                    .opacity(session.revealed ? 1 : 0)
                    .allowsHitTesting(session.revealed)
                    .accessibilityHidden(!session.revealed)
            }
            if answer, let result = session.assessment {
                let knownMistake =
                    item.card.distractors?.contains(session.response) == true && result.outcome == .missed
                WrittenFeedback(
                    result: result, response: session.response == session.solution ? "" : session.response,
                    correction: knownMistake ? card.explanation(forAnswer: session.response) : nil,
                    ink: ink)
            }
        }
        .multilineTextAlignment(.center)
    }

    #if os(iOS)
        @ViewBuilder private func mobileStudy(_ item: StudyItem) -> some View {
            if session.mode == .write && !session.revealed {
                WritingArea(
                    text: $draft, focus: $typing, theme: theme, checking: grading != nil,
                    skip: skip, check: { check() }, selfCheck: { check(allowModel: false) },
                    prompt: mobilePrompt(item))
            } else if panel != nil {
                mobilePrompt(item)
                    .padding(.bottom, max(150, coveredHeight + 8))
            } else {
                mobilePrompt(item)
                mobileActions
                    .frame(maxWidth: 640)
                    .padding(.horizontal, 18).padding(.bottom, 16)
            }
        }

        private func mobilePrompt(_ item: StudyItem) -> some View {
            GeometryReader { area in
                ScrollView {
                    question(item, answer: session.revealed && panel == nil, available: area.size)
                        .padding(.horizontal, 26).padding(.vertical, 16)
                        .frame(maxWidth: .infinity, minHeight: area.size.height)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if typing {
                                typing = false
                            } else if session.mode != .write && !session.revealed {
                                reveal()
                            }
                        }
                }
                .scrollBounceBehavior(typing ? .always : .basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                .overlay(alignment: .topTrailing) { enlargeButton(item) }
                .id(item.id + (session.revealed && panel == nil ? "-back" : "-front"))
                .transition(.opacity)
            }
        }

        @ViewBuilder private var mobileActions: some View {
            if !session.revealed {
                StudyPrimaryButton(title: "Show Answer", theme: theme, action: reveal)
                    .keyboardShortcut(.space, modifiers: [])
            } else if session.mode == .review {
                StudyRatings(
                    grades: session.assisted ? [.again, .hard] : Grade.allCases,
                    interval: interval, advance: { advance($0) })
            } else if session.mode == .practice {
                StudyPrimaryButton(title: "Continue", theme: theme) { advance() }
                    .keyboardShortcut(.space, modifiers: [])
            } else if let result = session.assessment, result.outcome == .correct || result.outcome == .missed {
                let success = result.outcome == .correct
                ConfirmationButtons(
                    secondary: success ? "Mark Missed" : "Mark Correct", primary: "Continue", theme: theme,
                    alternate: { advance(success ? .again : .good) }, confirm: { advance(success ? .good : .again) })
            } else {
                VStack(spacing: 10) {
                    if session.assessment?.canRetry == true {
                        if grading != nil {
                            ProgressView()
                        } else {
                            Button("Retry Check", systemImage: "arrow.clockwise") { check() }
                                .buttonStyle(.borderless)
                        }
                    }
                    ConfirmationButtons(
                        secondary: "Missed", primary: "Got It", theme: theme,
                        alternate: { advance(.again) }, confirm: { advance(.good) })
                }
            }
        }

        private func skip() {
            guard grading == nil else { return }
            typing = false
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                session.skip()
                draft = ""
            }
            if session.finished { model.refresh() }
        }
    #endif

    #if os(macOS)
        private func face(_ item: StudyItem) -> some View {
            let answer = session.revealed
            return GeometryReader { geometry in
                ScrollView {
                    question(item, answer: answer, available: geometry.size)
                        .id(answer && session.mode != .quiz)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                        .padding(session.mode == .write ? 18 : 26)
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .background(theme.paper.mix(with: .white, by: 0.52).gradient)
                .clipShape(.rect(cornerRadius: 25))
                .overlay(RoundedRectangle(cornerRadius: 25).strokeBorder(theme.ink.opacity(0.14)))
                .shadow(color: theme.ink.opacity(0.12), radius: 8, y: 5)
                .contentShape(Rectangle())
                .onTapGesture { if session.mode != .write && !answer { reveal() } }
                .scrollDismissesKeyboard(.interactively)
                .overlay(alignment: .topTrailing) { enlargeButton(item) }
            }
        }

        private var isBlank: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        @ViewBuilder private var writingControls: some View {
            if let result = session.assessment {
                HStack {
                    if result.outcome == .correct || result.outcome == .missed {
                        let success = result.outcome == .correct
                        Button(success ? "Mark Missed" : "Mark Correct") { advance(success ? .again : .good) }
                            .buttonStyle(.bordered)
                        Button("Continue") { advance(success ? .good : .again) }
                            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    } else {
                        if result.canRetry {
                            if grading != nil {
                                ProgressView().controlSize(.small)
                            } else {
                                Button("Retry Check", systemImage: "arrow.clockwise") { check() }
                                    .labelStyle(.iconOnly).help("Retry this answer on device")
                            }
                        }
                        Button("Missed") { advance(.again) }.buttonStyle(.bordered)
                        Button("Got It") { advance(.good) }.buttonStyle(.borderedProminent)
                    }
                }.controlSize(.large)
            } else {
                VStack(spacing: 12) {
                    TextField("Type your answer", text: $draft, axis: .vertical)
                        .accessibilityLabel("Your answer")
                        .textFieldStyle(.roundedBorder)
                        .font(.body).lineLimit(2...4)
                        .autocorrectionDisabled()
                        .focused($typing)
                        .disabled(grading != nil)
                        .submitLabel(.done)
                        .onSubmit { if !isBlank && grading == nil { check() } }
                        #if os(iOS)
                            .textInputAutocapitalization(.never)
                        #else
                            .onKeyPress(.return, phases: .down) { event in
                                guard event.modifiers.isEmpty else { return .ignored }
                                if !isBlank && grading == nil { check() }
                                return .handled
                            }
                        #endif
                        .task(id: item?.id) {
                            guard grading == nil else { return }
                            typing = true
                        }
                    if grading != nil {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Checking on device…").font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button("Self-check") { check(allowModel: false) }.buttonStyle(.bordered)
                        }.frame(minHeight: 42)
                    } else {
                        HStack {
                            Button("Show Answer") { check(allowModel: false) }.buttonStyle(.bordered)
                            Button("Check Answer") { check() }
                                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                                .disabled(isBlank)
                        }
                        .controlSize(.large)
                    }
                }
            }
        }
    #endif

    private func check(allowModel: Bool = true) {
        grading?.cancel()
        typing = false
        let answer = draft
        grading = Task { @MainActor in
            await session.check(answer, allowModel: allowModel)
            guard !Task.isCancelled else { return }
            grading = nil
            #if os(iOS)
                if horizontal == .compact, vertical == .regular, let card = item?.card,
                    card.backImage == nil, card.backAudio == nil, !session.solution.isEmpty
                {
                    panel = StudyVerdict(session: session, theme: theme)
                }
            #endif
        }
    }

    private func quizResponses(anchored: Bool) -> some View {
        QuizResponses(
            choices: session.choices, verdict: panel ?? StudyVerdict(session: session, theme: theme),
            anchored: anchored, showingPanel: panel != nil
        ) { choice in
            guard item != nil, !session.revealed else { return }
            do {
                try withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    try session.answer(choice)
                    #if os(iOS)
                        if anchored, horizontal == .compact, vertical == .regular {
                            panel = StudyVerdict(session: session, theme: theme)
                        }
                    #endif
                }
            } catch { issue = error.localizedDescription }
        } advance: {
            advance()
        }
    }

    #if os(macOS)
        @ViewBuilder var controls: some View {
            if !session.revealed {
                Button("Show Answer") { reveal() }.keyboardShortcut(.space, modifiers: [])
                    .buttonStyle(.borderedProminent).controlSize(.extraLarge)
            } else if session.mode == .review {
                HStack(spacing: 8) {
                    ForEach(session.assisted ? [Grade.again, .hard] : Grade.allCases, id: \.self) { grade in
                        Button {
                            advance(grade)
                        } label: {
                            VStack(spacing: 4) {
                                Text(grade.label).fontWeight(.semibold)
                                Text(interval(grade)).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                        }
                        .keyboardShortcut(KeyEquivalent(Character(String(grade.rawValue))), modifiers: [])
                        .buttonStyle(.bordered)
                        .help("\(grade.rawValue) · \(grade.label)")
                    }
                }
            } else if session.mode == .quiz {
                HStack {
                    Button("Missed") { advance(.again) }.buttonStyle(.bordered)
                    Button("Got It") { advance(.good) }.buttonStyle(.borderedProminent)
                }.controlSize(.large)
            } else {
                Button("Continue") { advance() }.keyboardShortcut(.space, modifiers: [])
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
    #endif

    var completion: some View {
        let skipped = session.skipped.count
        let done = session.missed.isEmpty && skipped == 0
        let answered = session.items.count - skipped - session.expiredCount
        let score = answered == 0 ? "No answers graded" : "\(session.correct) of \(answered) correct"
        return VStack(spacing: 18) {
            Spacer()
            Image(systemName: done ? "checkmark.circle.fill" : "arrow.counterclockwise.circle.fill")
                .font(.system(size: 62)).foregroundStyle(done ? Color.green : .orange)
                .accessibilityHidden(true)
            Text(session.mode.scored ? score : "Session complete")
                .font(.title.bold())
            if skipped > 0 {
                Text("\(skipped) skipped · No grade recorded").foregroundStyle(.secondary)
            }
            if session.expiredCount > 0 {
                Text("Time’s up · \(session.expiredCount) unanswered").foregroundStyle(.secondary)
            }
            if session.mode == .review {
                Text("\(session.items.count) reviewed · \(session.missed.count) to revisit")
                if model.due > 0 {
                    Text("\(model.due) more due in your library.").foregroundStyle(.secondary)
                }
            } else {
                Text("Your review schedule hasn’t changed.").foregroundStyle(.secondary)
            }
            if !session.missed.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(session.missed) { item in
                            let example = session.problem(for: item.id)
                            Button {
                                detail = .history(item.card)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        MathText(example?.question ?? item.card.questionPreview, compact: true)
                                            .fontWeight(.medium).lineLimit(2)
                                        MathText(example?.answer ?? item.card.answerPreview, compact: true)
                                            .lineLimit(2).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 12)
                                    Image(systemName: "square.and.pencil").foregroundStyle(.secondary)
                                }
                                .multilineTextAlignment(.leading)
                                .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Card History & Notes")
                            .accessibilityHint("Open card history and add a mistake note")
                            Divider()
                        }
                    }
                }.frame(maxHeight: 180)
            }
            HStack {
                if session.mode.scored && !done {
                    let retry =
                        skipped == 0
                        ? "Retry Missed" : session.missed.isEmpty ? "Retry Skipped" : "Retry Missed & Skipped"
                    Button(retry) { session.retryMissed() }.buttonStyle(.bordered)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }.controlSize(.large)
            Spacer()
        }.padding(22)
    }

    func interval(_ grade: Grade) -> String {
        let now = Date.now
        let current = item?.schedule ?? Schedule(now: now)
        guard let next = try? current.next(grade, algorithm: deck?.algorithm ?? .fsrs, at: now) else { return "—" }
        let minutes = max(1, Int(next.due.timeIntervalSince(now).rounded() / 60))
        if minutes < 60 { return "\(minutes)m" }
        if minutes < 1440 { return "\(minutes / 60)h" }
        return "\(minutes / 1440)d"
    }

    private func reveal() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { session.reveal() }
    }

    private func advance(_ grade: Grade? = nil) {
        do {
            grading?.cancel()
            grading = nil
            try withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { try session.advance(grade: grade) }
            draft = ""
            if session.finished { model.refresh() }
        } catch { issue = error.localizedDescription }
    }
}

private struct StudyPaper: View {
    @Environment(\.colorScheme) private var scheme
    let theme: Theme
    let icon: DeckIcon?

    var body: some View {
        let dark = scheme == .dark
        let top = dark ? theme.ink.mix(with: .black, by: 0.57) : theme.paper.mix(with: .white, by: 0.58)
        let bottom = dark ? theme.ink.mix(with: .black, by: 0.21) : theme.paper
        LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
            .overlay {
                GeometryReader { proxy in
                    let side = min(480, proxy.size.width * 0.87)
                    DeckIllustration(theme: theme, icon: icon)
                        .frame(width: side, height: side)
                        .position(x: proxy.size.width * 0.97, y: proxy.size.height * 0.47)
                        .opacity(dark ? 0.17 : 0.11)
                }
                .clipped()
                .accessibilityHidden(true)
            }
            .allowsHitTesting(false)
    }
}

private struct SessionProgress: View {
    let index: Int
    let count: Int
    let answered: Bool
    let tint: Color

    var body: some View {
        GeometryReader { geometry in
            let stride = geometry.size.width / CGFloat(max(1, count))
            HStack(spacing: min(4, stride * 0.24)) {
                ForEach(0..<count, id: \.self) { position in
                    let complete = position < index || (position == index && answered)
                    Capsule().fill(tint.opacity(complete ? 1 : position == index ? 0.63 : 0.15))
                }
            }
        }
        .frame(height: 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Session progress")
        .accessibilityValue("\(min(count, index + 1)) of \(count)")
    }
}

private struct WrittenFeedback: View {
    let result: WrittenAssessment
    let response: String
    let correction: String?
    let ink: Color

    private var symbol: String {
        switch result.outcome {
        case .correct: "checkmark.circle.fill"
        case .missed: "arrow.counterclockwise.circle.fill"
        case .close: "circle.lefthalf.filled"
        case .selfCheck: "rectangle.on.rectangle"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !response.isEmpty {
                Text("YOUR ANSWER").font(.caption.bold()).tracking(1)
                    .foregroundStyle(ink.opacity(0.7))
                MathText(response).textSelection(.enabled)
                Divider()
            }
            HStack {
                Label(result.outcome.rawValue, systemImage: symbol).font(.headline)
                Spacer()
                Text(result.source.rawValue).font(.caption).foregroundStyle(ink.opacity(0.75))
            }
            MathText(correction ?? result.explanation, size: 16)
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
        .foregroundStyle(ink)
        #if os(macOS)
            .padding(16)
            .background(.white.opacity(0.65), in: .rect(cornerRadius: 15))
        #else
            .padding(.top, 12)
            .overlay(alignment: .top) { Divider() }
        #endif
        .frame(maxWidth: 485)
    }
}
