import CardKit
import Foundation
import Observation

/// Paces the model's output for the composer. Cards are dealt one at a time even
/// when several finish together, and collected before a revision replaces them.
@Observable final class ComposerSession {
    enum Stage { case asking, writing, showing }

    private(set) var stage = Stage.asking
    /// The text inside the bubble while the model reads it.
    private(set) var request = ""
    /// The cover and every card written so far.
    private(set) var draft: DeckDraft?
    /// Cards with a place in the grid. A card not yet in `dealt` is still in the bubble.
    private(set) var table: [DeckDraft.Card] = []
    private(set) var dealt = Set<UUID>()
    private(set) var deals = 0
    private(set) var working = false
    /// False while an undo deals an earlier deck again.
    private(set) var writing = false
    var issue: String?
    private var history: [DeckDraft] = []
    private var operation: Task<Void, Never>?

    var canUndo: Bool { !working && !history.isEmpty }
    var canAdd: Bool { !working && draft?.cards.isEmpty == false }

    /// Returns the text to put back in the field if nothing could be written.
    func submit(_ text: String, restore: @escaping (String) -> Void) {
        guard !working else { return }
        let previous = stage == .showing ? draft : nil
        working = true
        writing = true
        issue = nil
        request = text
        stage = .writing
        operation = Task {
            defer {
                working = false
                writing = false
            }
            let started = ContinuousClock.now
            await collect()
            do {
                for try await update in DeckComposer.compose(text, revising: previous) {
                    // Leave time to see the request settle inside the bubble.
                    try await Task.sleep(until: started + .seconds(1.3), clock: .continuous)
                    try await show(update)
                }
                try Task.checkCancellation()
                if let previous { history.append(previous) }
                issue = previous == nil ? DeckComposer.limitNotice(for: text) : nil
            } catch {
                writing = false
                let stopped = error is CancellationError || Task.isCancelled
                if !stopped { issue = error.localizedDescription }
                if let previous {
                    restore(text)
                    await Task { try? await self.show(previous) }.value
                } else if table.isEmpty {
                    restore(text)
                    draft = nil
                    stage = .asking
                } else {
                    // Stopping early keeps the finished cards.
                    draft?.cards = table
                }
            }
        }
    }

    func stop() { operation?.cancel() }

    func undo() {
        guard canUndo, let previous = history.popLast() else { return }
        working = true
        issue = nil
        operation = Task {
            defer { working = false }
            try? await show(previous)
        }
    }

    func remove(_ card: DeckDraft.Card) {
        guard !working, var next = draft else { return }
        history.append(next)
        next.cards.removeAll { $0.id == card.id }
        draft = next
        table = next.cards
        dealt.remove(card.id)
    }

    /// Cards already on the table stay where they are. Others return to the bubble first.
    private func show(_ update: DeckDraft) async throws {
        let wanted = Set(update.cards.map(\.id))
        if table.contains(where: { !wanted.contains($0.id) }) {
            if wanted.isDisjoint(with: dealt) {
                await collect()
            } else {
                table.removeAll { !wanted.contains($0.id) }
                dealt.formIntersection(wanted)
            }
        }
        try Task.checkCancellation()
        draft = update
        if stage != .showing {
            stage = .showing
            // The cover forms before the first card leaves it.
            try await Task.sleep(for: .milliseconds(420))
        }
        let missing = update.cards.contains { !dealt.contains($0.id) }
        table = update.cards
        guard missing else { return }
        for card in update.cards where !dealt.contains(card.id) {
            // Give the new slot one layout pass so the card knows where to land.
            try await Task.sleep(for: .milliseconds(30))
            dealt.insert(card.id)
            deals += 1
            try await Task.sleep(for: .milliseconds(110))
        }
    }

    private func collect() async {
        guard !table.isEmpty else { return }
        dealt.removeAll()
        // Finish the exit even if the request is stopped.
        await Task { try? await Task.sleep(for: .milliseconds(430)) }.value
        table = []
    }
}
