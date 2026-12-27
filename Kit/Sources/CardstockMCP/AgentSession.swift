import CardKit
import Foundation

/// All tokens are local to the current stdio process. Proposals and scores
/// can be committed once. Draws can be revisited for hints, grading and reveal.
@MainActor final class AgentSession {
    private struct Preview {
        let proposal: AgentProposal
        let rows: [JSON]
        var shown = Set<Int>()
        let created = Date.now
    }
    /// Keep the index of a recognized option, never the learner's raw
    /// response. Recording validates the card revision before returning it.
    private struct PendingCheck {
        let date = Date.now
        let check: AnswerCheck
        let wrongOption: Int?

        func addExplanations(for card: Flashcard, to output: inout JSON) {
            // Formula explanations belong to a particular generated draw.
            guard card.formula == nil else { return }
            if let reason = card.answerExplanation { output["answer_explanation"] = reason }
            if let index = wrongOption, let options = card.distractors, options.indices.contains(index),
                let reason = card.explanation(forAnswer: options[index])
            {
                output["wrong_answer_explanation"] = reason
            }
        }
    }
    private var batches = [String: Preview]()
    private var checks = [String: PendingCheck]()
    private var draws = [String: (date: Date, draw: AgentFormulaDraw)]()

    func expireOldEntries() {
        let cutoff = Date.now.addingTimeInterval(-900)
        batches = batches.filter { $0.value.created > cutoff }
        checks = checks.filter { $0.value.date > cutoff }
        draws = draws.filter { $0.value.date > cutoff }
    }

    func startDraw(for card: Flashcard, in library: Library) throws -> (id: String, problem: FormulaProblem) {
        let draw = try library.formulaDraw(for: card)
        if draws.count >= 100, let first = draws.min(by: { $0.value.date < $1.value.date }) {
            draws[first.key] = nil
        }
        let id = UUID().uuidString
        draws[id] = (.now, draw)
        return (id, draw.problem)
    }

    func draw(_ id: String) throws -> AgentFormulaDraw {
        guard let draw = draws[id]?.draw else {
            throw LibraryError("Unknown or expired draw_id. Request a fresh question.")
        }
        return draw
    }

    func assessment(
        _ result: AnswerCheck, card: Flashcard, response: String, readOnly: Bool, includeExplanations: Bool
    ) -> JSON {
        let verdict =
            switch result.verdict {
            case .correct: "correct"
            case .close: "close"
            case .missed: "missed"
            case .selfCheck: "self_check"
            }
        var info: JSON = [
            "verdict": verdict, "method": result.method.rawValue,
            "mode": result.written ? "written" : "quiz", "assisted": result.assisted, "recorded": false,
        ]
        let option = response.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = result.verdict == .missed ? card.distractors?.firstIndex(of: option) : nil
        let pending = PendingCheck(check: result, wrongOption: selected)
        if includeExplanations { pending.addExplanations(for: card, to: &info) }
        if !readOnly {
            if checks.count >= 100, let first = checks.min(by: { $0.value.date < $1.value.date }) {
                checks[first.key] = nil
            }
            let id = UUID().uuidString
            checks[id] = pending
            info["check_id"] = id
        }
        return info
    }

    func record(_ id: String, correct: Bool, in library: Library) throws -> JSON {
        guard let pending = checks[id] else { throw LibraryError("Unknown, completed or expired answer check.") }
        let check = pending.check
        let card = try library.card(check.cardID)
        try library.recordAnswer(check, correct: correct)
        checks[id] = nil
        var info: JSON = [
            "card_id": check.cardID, "recorded": true, "correct": correct && !check.assisted,
            "assisted": check.assisted, "mode": check.written ? "written" : "quiz",
        ]
        pending.addExplanations(for: card, to: &info)
        return info
    }

    func stage(_ proposal: AgentProposal) throws -> JSON {
        let rows = try proposal.changes.map(Self.row)
        if batches.count >= 8, let first = batches.min(by: { $0.value.created < $1.value.created }) {
            batches[first.key] = nil
        }
        let id = UUID().uuidString
        batches[id] = Preview(proposal: proposal, rows: rows)
        return try preview(id, offset: 0)
    }

    func preview(_ id: String, offset: Int) throws -> JSON {
        guard var batch = batches[id] else { throw LibraryError("Unknown, completed or expired proposal.") }
        guard batch.rows.indices.contains(offset) else { throw LibraryError("Offset is outside this proposal.") }
        let end = min(offset + 3, batch.rows.count)
        batch.shown.formUnion(offset..<end)
        batches[id] = batch
        var result: JSON = [
            "proposal_id": id, "deck_id": batch.proposal.deckID, "changes": Array(batch.rows[offset..<end]),
            "total": batch.rows.count, "all_previewed": batch.shown.count == batch.rows.count, "applied": false,
        ]
        if end < batch.rows.count { result["next_offset"] = end }
        return result
    }

    func apply(_ id: String, to library: Library) throws -> JSON {
        guard let batch = batches[id] else { throw LibraryError("Unknown, completed or expired proposal.") }
        guard batch.rows.count == batch.shown.count else {
            throw LibraryError("Review every page of changes with review_proposal before approving this batch.")
        }
        try library.apply(batch.proposal)
        batches[id] = nil
        return ["applied": true, "card_ids": batch.proposal.changes.map(\.card.id)]
    }

    private static func row(_ edit: AgentDraft) throws -> JSON {
        let previous = edit.before
        let card = edit.card
        var fields = JSON()
        func field<T: Equatable>(_ key: String, _ old: T?, _ new: T, _ empty: T) {
            if let old {
                if old != new { fields[key] = ["before": old, "after": new] }
            } else if new != empty {
                fields[key] = ["after": new]
            }
        }
        field("front", previous?.front, card.front, "")
        field("back", previous?.back, card.back, "")
        field("source", previous.map { $0.source ?? "" }, card.source ?? "", "")
        field("category", previous.map { $0.category ?? "" }, card.category ?? "", "")
        field("tags", previous?.tags, card.tags, [])
        field("wrong_answers", previous.map { $0.distractors ?? [] }, card.distractors ?? [], [])
        field("answer_explanation", previous.map { $0.answerExplanation ?? "" }, card.answerExplanation ?? "", "")
        field(
            "wrong_answer_explanations", previous.map { $0.distractorExplanations ?? [:] },
            card.distractorExplanations ?? [:], [:])
        field("hints", previous.map { $0.hints ?? [] }, card.hints ?? [], [])
        field("starred", previous?.starred, card.starred, false)
        var row: JSON = ["card_id": card.id, "action": previous == nil ? "add" : "update", "fields": fields]
        if let previous, fields["front"] == nil {
            row["prompt"] = String(previous.front.prefix(180))
            row["prompt_truncated"] = previous.front.count > 180
        }
        guard !fields.isEmpty, try JSONSerialization.data(withJSONObject: row).count <= 8_000,
            try JSONEncoder().encode(card).count <= 80_000
        else {
            throw LibraryError("Keep each complete change preview under 8 KB and each card under 80 KB.")
        }
        return row
    }
}
