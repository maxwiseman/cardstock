import CardKit
import SwiftUI

/// Keep each explanation on the same row as its answer during editing.
/// The stored keys are derived from the final answer text only when saving.
@Observable final class QuizAlternative: Identifiable {
    let id = UUID()
    var answer: String
    var explanation: String

    init(answer: String = "", explanation: String = "") {
        self.answer = answer
        self.explanation = explanation
    }
}

struct QuizDraft {
    var correctExplanation: String
    var alternatives: [QuizAlternative]

    init(_ card: Flashcard) {
        correctExplanation = card.answerExplanation ?? ""
        alternatives = (card.distractors ?? []).map {
            let key = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return QuizAlternative(answer: $0, explanation: card.distractorExplanations?[key] ?? "")
        }
        if alternatives.isEmpty { alternatives.append(QuizAlternative()) }
    }

    func changed(from card: Flashcard) -> Bool {
        if correctExplanation != (card.answerExplanation ?? "") { return true }
        let answers = card.distractors ?? []
        let edits = alternatives.filter { !$0.answer.isEmpty || !$0.explanation.isEmpty }
        guard answers.count == edits.count else { return true }
        return zip(answers, edits).contains { answer, row in
            let key = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            return answer != row.answer || row.explanation != (card.distractorExplanations?[key] ?? "")
        }
    }

    func validationIssue(for back: String) -> String? {
        if correctExplanation.trimmingCharacters(in: .whitespacesAndNewlines).count > 2_000 {
            return "Keep the correct answer explanation to 2,000 characters or fewer."
        }
        var used = Set([back.trimmingCharacters(in: .whitespacesAndNewlines)])
        for (index, row) in alternatives.enumerated() {
            let answer = row.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            let explanation = row.explanation.trimmingCharacters(in: .whitespacesAndNewlines)
            if answer.isEmpty {
                if explanation.isEmpty { continue }
                return "Enter alternative \(index + 1) or clear its explanation."
            }
            if !used.insert(answer).inserted {
                return "Alternative \(index + 1) duplicates another answer."
            }
            if answer.count > 300 { return "Keep alternative \(index + 1) to 300 characters or fewer." }
            if explanation.count > 2_000 {
                return "Keep the explanation for alternative \(index + 1) to 2,000 characters or fewer."
            }
        }
        return nil
    }

    func apply(to card: inout Flashcard) throws {
        if let message = validationIssue(for: card.back) { throw LibraryError(message) }
        var choices = [String]()
        var explanations = [String: String]()
        for row in alternatives {
            let answer = row.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !answer.isEmpty else { continue }
            choices.append(answer)
            let explanation = row.explanation.trimmingCharacters(in: .whitespacesAndNewlines)
            if !explanation.isEmpty { explanations[answer] = explanation }
        }
        let correct = correctExplanation.trimmingCharacters(in: .whitespacesAndNewlines)
        card.answerExplanation = correct.isEmpty ? nil : correct
        card.distractors = choices.isEmpty ? nil : choices
        card.distractorExplanations = explanations.isEmpty ? nil : explanations
    }
}

struct QuizEditor: View {
    @Environment(Workspace.self) private var model
    let card: Flashcard
    @Binding var draft: QuizDraft
    @Binding var related: Set<String>
    @State private var search = ""
    @State private var rows: [StudyItem] = []
    @State private var hasMore = false
    @State private var issue: String?
    @State private var linkedOnly = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !card.back.isEmpty || !draft.correctExplanation.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Correct answer", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    if !card.back.isEmpty { MathText(card.back, size: 17).font(.headline).lineLimit(3) }
                    ExplanationField(
                        label: "Why it’s correct", prompt: "Explain the correct answer",
                        text: $draft.correctExplanation)
                }
            }
            Text("Alternative answers").font(.headline)
            Text(
                "Quiz needs at least one plausible wrong answer. It uses up to three of yours first, then tries related cards and similar answers in the same category."
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(draft.alternatives.enumerated()), id: \.element.id) { index, row in
                AlternativeRow(row: row, number: index + 1) {
                    draft.alternatives.removeAll { $0.id == row.id }
                }
            }
            if draft.alternatives.count < 12 {
                Button("Add Alternative", systemImage: "plus") { draft.alternatives.append(QuizAlternative()) }
                    .buttonStyle(.borderless)
            }
            Divider()
            HStack {
                Text("Related cards").font(.headline)
                Spacer()
                Button(linkedOnly ? "Show All" : "\(related.count) linked") { linkedOnly.toggle() }
                    .disabled(!linkedOnly && related.isEmpty).buttonStyle(.borderless)
            }
            Text(
                "Links go both ways. Cardstock spaces related prompts apart when possible so one answer doesn’t give away the next."
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !linkedOnly {
                TextField("Search this deck", text: $search).textFieldStyle(.roundedBorder)
            }
            if let issue { Text(issue).foregroundStyle(.red) }
            if rows.isEmpty {
                Text(linkedOnly ? "No linked cards." : "No other matching cards.").foregroundStyle(.secondary)
            }
            LazyVStack(spacing: 0) {
                ForEach(rows) { row in
                    Button {
                        if !related.insert(row.id).inserted { related.remove(row.id) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: related.contains(row.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(related.contains(row.id) ? Color.accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                MathText(row.card.questionPreview, compact: true)
                                    .lineLimit(1)
                                MathText(row.card.back.isEmpty ? "Media answer" : row.card.back, compact: true)
                                    .foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                        }.contentShape(Rectangle()).padding(.vertical, 9)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(related.contains(row.id) ? .isSelected : [])
                    Divider()
                }
                if hasMore { Button("Show More") { load(reset: false) }.padding(8) }
            }
        }
        .task(id: search) {
            if !search.isEmpty { do { try await Task.sleep(for: .milliseconds(140)) } catch { return } }
            load(reset: true)
        }
        .onChange(of: linkedOnly) { load(reset: true) }
    }

    func load(reset: Bool) {
        do {
            if linkedOnly {
                rows = try related.sorted().map { id in
                    try model.library.item(id)
                }
                hasMore = false
            } else {
                let page = try model.library.items(
                    deckID: card.deckID, search: search, limit: 41,
                    offset: reset ? 0 : rows.count, excluding: [card.id])
                if reset { rows.removeAll() }
                rows.append(contentsOf: page.prefix(40))
                hasMore = page.count > 40
            }
        } catch { issue = error.localizedDescription }
    }
}

private struct AlternativeRow: View {
    @Bindable var row: QuizAlternative
    let number: Int
    let remove: () -> Void
    @State private var confirmingRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Alternative \(number)", text: $row.answer, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.roundedBorder)
                Button {
                    if row.explanation.isEmpty { remove() } else { confirmingRemoval = true }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel("Remove alternative \(number)")
                .confirmationDialog(
                    "Remove this alternative and its explanation?", isPresented: $confirmingRemoval,
                    titleVisibility: .visible
                ) {
                    Button("Remove Alternative", role: .destructive, action: remove)
                    Button("Cancel", role: .cancel) {}
                }
            }
            if MathMarkup(row.answer).hasMath {
                MathText(row.answer, size: 17, showsErrors: true)
                    .padding(.leading, 8).foregroundStyle(.secondary)
            }
            if !row.answer.isEmpty || !row.explanation.isEmpty {
                ExplanationField(
                    label: "Why it’s incorrect", prompt: "Explain the mistake in alternative \(number)",
                    text: $row.explanation)
            }
        }
    }
}

private struct ExplanationField: View {
    let label: String
    let prompt: String
    @Binding var text: String
    @State private var expanded: Bool

    init(label: String, prompt: String, text: Binding<String>) {
        self.label = label
        self.prompt = prompt
        _text = text
        _expanded = State(initialValue: !text.wrappedValue.isEmpty)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            TextField(prompt, text: $text, axis: .vertical)
                .lineLimit(1...5).textFieldStyle(.roundedBorder).padding(.top, 4)
        } label: {
            Text(label).font(.callout).foregroundStyle(.secondary).accessibilityLabel(prompt)
        }
    }
}
