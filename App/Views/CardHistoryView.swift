import CardKit
import SwiftUI

struct CardHistoryView: View {
    @Environment(Workspace.self) private var model
    let card: Flashcard
    var example: FormulaProblem? = nil
    @State private var savedExample: FormulaProblem?
    @State private var showFullCard = false
    @State private var events = [CardEvent]()
    @State private var schedule: Schedule?
    @State private var note = ""
    @State private var initial = ""
    @State private var error: String?
    @State private var more = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        EditorFrame(
            title: "Card History", action: note == initial ? "Done" : "Save", disabled: note.count > 6000,
            hasChanges: note != initial, save: save
        ) {
            Form {
                if let error { Text(error).foregroundStyle(.red) }
                Section {
                    cardPreview
                    if let source = card.source { CardSource(text: source) }
                    if let schedule {
                        let algorithm = model.summary(card.deckID)?.deck.algorithm ?? .fsrs
                        LabeledContent(
                            "Next review", value: schedule.due.formatted(date: .abbreviated, time: .shortened))
                        if let recall = schedule.predictedRecall(algorithm: algorithm) {
                            LabeledContent(
                                "Estimated recall", value: recall.formatted(.percent.precision(.fractionLength(0))))
                        }
                        if schedule.memory.difficulty > 0 {
                            LabeledContent(
                                "FSRS difficulty",
                                value:
                                    "\(schedule.memory.difficulty.formatted(.number.precision(.fractionLength(1)))) / 10"
                            )
                        }
                    } else {
                        Text("No review scheduled").foregroundStyle(.secondary)
                    }
                }
                Section {
                    TextField("What tripped you up? How will you remember it?", text: $note, axis: .vertical)
                        .lineLimit(2...6).textFieldStyle(.plain)
                    if note.count > 6000 { Text("Use at most 6,000 characters.").foregroundStyle(.red) }
                } header: {
                    Text("Mistake Notebook")
                } footer: {
                    Text("Notes are private to your library. Clear this field to remove the note.")
                }
                Section("Activity") {
                    if events.isEmpty { Text("No scored answers yet").foregroundStyle(.secondary) }
                    ForEach(events) { event in
                        HStack {
                            Image(
                                systemName: event.correct
                                    ? "checkmark.circle.fill" : "arrow.counterclockwise.circle.fill"
                            )
                            .foregroundStyle(event.correct ? Color.green : Color.orange)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(label(event)).fontWeight(.medium)
                                let details = [
                                    event.context?.confidence?.title,
                                    event.context?.assisted == true ? "Used hints" : nil,
                                ].compactMap { $0 }
                                if !details.isEmpty {
                                    Text(details.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(event.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if more { Button("Show Earlier Activity") { loadEvents() } }
                }
            }.formStyle(.grouped)
        }
        .task {
            do {
                let saved = try model.library.note(for: card.id)
                initial = saved?.body ?? ""
                savedExample = saved?.example
                note = initial
                schedule = try model.library.schedule(card.id)
                loadEvents()
            } catch { self.error = error.localizedDescription }
        }
        #if os(macOS)
            .frame(width: 510, height: 565)
        #endif
    }

    @ViewBuilder private var cardPreview: some View {
        let problem = example ?? savedExample
        let question = problem?.question ?? card.questionPreview
        let answer = problem?.answer ?? card.answerPreview
        let media = [card.frontImage, card.backImage, card.frontAudio, card.backAudio].contains { $0 != nil }
        VStack(alignment: .leading, spacing: 6) {
            MathText(question, compact: !showFullCard).font(.headline).lineLimit(showFullCard ? nil : 3)
            MathText(answer, compact: !showFullCard).foregroundStyle(.secondary).lineLimit(showFullCard ? nil : 3)
            if problem != nil || media || question.count + answer.count > 120 || question.contains("\n")
                || answer.contains("\n")
            {
                Button(showFullCard ? "Show Less" : "View Full Card") { showFullCard.toggle() }
                    .buttonStyle(.borderless)
            }
            if showFullCard, let problem {
                Text(problem.explanation).font(.callout.monospaced()).textSelection(.enabled)
            }
            if showFullCard && media {
                if let mask = card.occlusion, let id = card.frontImage, let bytes = try? model.library.media(id) {
                    MaskedPicture(data: bytes, mask: mask, revealed: true, maximumHeight: 185)
                        .frame(height: 185)
                } else {
                    AttachmentView(
                        image: card.frontImage.flatMap { try? model.library.media($0) },
                        audio: card.frontAudio.flatMap { try? model.library.media($0) })
                    AttachmentView(
                        image: card.backImage.flatMap { try? model.library.media($0) },
                        audio: card.backAudio.flatMap { try? model.library.media($0) })
                }
            }
        }.padding(.vertical, 3)
    }

    private func label(_ event: CardEvent) -> String {
        if let grade = event.grade { return "Review · \(grade.label)" }
        return (event.evidence == .quiz ? "Quiz" : "Written") + (event.correct ? " · Correct" : " · Missed")
    }

    private func loadEvents() {
        do {
            let batch = try model.library.history(of: card.id, limit: 31, offset: events.count)
            events.append(contentsOf: batch.prefix(30))
            more = batch.count > 30
        } catch { self.error = error.localizedDescription }
    }

    private func save() {
        do {
            if note != initial {
                try model.library.saveNote(note, for: card.id, example: example)
                model.refresh()
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct CardSource: View {
    let text: String
    var body: some View {
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(),
            ["https", "http"].contains(scheme), let host = url.host, !host.isEmpty, url.user == nil, url.password == nil
        {
            Link(destination: url) { Label(host, systemImage: "arrow.up.right.square") }
                .help(text)
        } else {
            Label(text, systemImage: "doc.text").font(.callout).textSelection(.enabled)
        }
    }
}
