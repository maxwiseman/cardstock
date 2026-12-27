import CardKit
import Foundation

extension Server {
    static let drawIDSchema: JSON = [
        "type": "string", "minLength": 1, "maxLength": 36,
        "description": "Use the draw_id delivered with this formula question to keep the same numbers.",
    ]

    /// Browsing shows the editor's saved example. A practice draw gets a new
    /// problem whose question and answer always travel under the same ID.
    func studyContent(_ card: Flashcard, start: Bool, drawID: String? = nil, reveal: Bool = false) throws
        -> (front: String, back: String, info: JSON)
    {
        let id: String
        let problem: FormulaProblem
        if let drawID {
            let draw = try session.draw(drawID)
            try db.validate(draw, for: card)
            id = drawID
            problem = draw.problem
        } else if card.needsMediaForPractice {
            return (
                card.front, card.back,
                [
                    "requires_cardstock": true, "has_occlusion": card.occlusion != nil,
                    "practice": "Open this card in Cardstock to study its diagram, image or audio.",
                ]
            )
        } else if card.formula == nil {
            return (card.front, card.back, [:])
        } else if start {
            (id, problem) = try session.startDraw(for: card, in: db)
        } else {
            return (
                card.front, card.back,
                [
                    "has_formula": true, "stored_example": true,
                    "practice": "Use prompt_only to draw a problem, or pass its draw_id to see the solution.",
                ]
            )
        }
        var info: JSON = ["has_formula": true, "draw_id": id, "mode": "written"]
        if reveal {
            info["explanation"] = problem.explanation
            info["unit"] = problem.unit
            info["tolerance"] = problem.tolerance
        }
        return (problem.question, problem.answer, info)
    }

    private static let sets: [String: SmartSet] = [
        "frequent_misses": .frequentMisses, "neglected": .neglected,
        "weak_formulas": .weakFormulas, "confident_misses": .overconfident,
        "second_guesses": .hesitant,
    ]

    func studyTools(page: JSON) -> [JSON] {
        let text = ["type": "string"]
        let flag = ["type": "boolean"]
        let paged: JSON = ["deck_id": text, "limit": page, "offset": ["type": "integer", "minimum": 0]]
        let sets = Self.sets.keys.sorted() + ["summary", "exam", "confusions", "formulas", "blanks"]
        return [
            tool(
                "compare_study_guide",
                "Check 1–40 topics against the deck. A match means all topic terms occur on one card. Review partial and missing terms for possible gaps. Returns up to 3 card IDs per topic.",
                paged.merging([
                    "topics": [
                        "type": "array", "minItems": 1, "maxItems": 40,
                        "items": ["type": "string", "minLength": 1, "maxLength": 160],
                    ],
                    "gaps_only": flag,
                ]) { $1 }, ["deck_id", "topics"]),
            tool(
                "audit_deck",
                "Find likely duplicates, conflicting answers to the same prompt, generic prompts, identical sides and long prompts. Returns issue counts and a page of card IDs. No edits.",
                paged, ["deck_id"]),
            tool(
                "study_insights",
                "Return today's exam plan and smart set counts. Request a set to page through its card IDs, or confusions for repeatedly mixed-up pairs. No answers.",
                paged.merging(["set": ["type": "string", "enum": sets]]) { $1 }, ["deck_id"]),
            tool(
                "check_answer",
                "Check one response without recording a score. Feedback is hidden by default. For formulas pass draw_id and the answer with units. Use multiple_choice for exact option text. Other written answers can use on-device grading.",
                [
                    "card_id": text, "response": ["type": "string", "minLength": 1, "maxLength": 4000],
                    "draw_id": Self.drawIDSchema,
                    "multiple_choice": flag, "allow_model": flag,
                    "include_explanations": [
                        "type": "boolean",
                        "description":
                            "After the learner answers, show authored reasons for the reference and selected wrong answer. May reveal the answer.",
                    ],
                    "confidence": ["type": "string", "enum": ["guessing", "unsure", "certain"]],
                    "hints_used": [
                        "type": "integer", "minimum": 0, "maximum": 5,
                        "description": "Number of hints used. Assisted answers count as misses.",
                    ],
                ], ["card_id", "response"]),
        ]
    }

    func editingTools(fields: JSON) -> [JSON] {
        let text = ["type": "string"]
        let flag = ["type": "boolean"]
        let confirm: JSON = ["type": "boolean", "description": "Only true once the learner explicitly confirms."]
        let section = schema(
            [
                "source": ["type": "string", "minLength": 1, "maxLength": 1000],
                "text": ["type": "string", "minLength": 1, "maxLength": 16_000],
                "category": text,
                "blank_terms": [
                    "type": "array", "maxItems": 25, "items": ["type": "string", "minLength": 1, "maxLength": 120],
                ],
            ], ["source", "text"])
        let draft = schema(fields.merging(["card_id": text]) { $1 }, [])
        return [
            tool(
                "propose_cards_from_notes",
                "Preview up to 25 cards from notes, slides or chapters supplied as excerpts. Include page or slide in each source. Use Term: definition, tab-separated pairs or Question? Answer on separate lines. For prose supply blank_terms to make cloze cards. No library changes.",
                ["deck_id": text, "sections": ["type": "array", "minItems": 1, "maxItems": 25, "items": section]],
                ["deck_id", "sections"]),
            tool(
                "propose_card_edits",
                "Preview 1–25 changes in one deck. Supply card_id to edit only given fields or omit it and supply front and back to add a card. Include source for drafted cards. No library changes.",
                ["deck_id": text, "changes": ["type": "array", "minItems": 1, "maxItems": 25, "items": draft]],
                ["deck_id", "changes"]),
            tool(
                "review_proposal",
                "Read another page of a proposal in this session using next_offset. Show all changes to the learner before asking for approval. Proposals expire after 15 minutes.",
                ["proposal_id": text, "offset": ["type": "integer", "minimum": 0, "maximum": 24]], ["proposal_id"]),
            tool(
                "apply_proposal",
                "Apply a fully previewed proposal only after the learner approves. All changes succeed together or none are saved. Stale proposals are rejected.",
                ["proposal_id": text, "confirmed": confirm], ["proposal_id", "confirmed"], write: true),
            tool(
                "record_quiz_result",
                "Record a confirmed check_answer grade once and return relevant authored explanations. Written and multiple-choice scores are separate. Never changes the review schedule.",
                ["check_id": text, "correct": flag, "confirmed": confirm], ["check_id", "correct", "confirmed"],
                write: true),
        ]
    }

    static func editedCard(_ fields: JSON, in deckID: String, existing: Flashcard? = nil) throws -> Flashcard {
        var card = existing ?? Flashcard(deckID: deckID, front: "", back: "")
        if let front = fields["front"] as? String { card.front = front }
        if let back = fields["back"] as? String { card.back = back }
        if let existing, existing.formula != nil || existing.occlusion != nil,
            existing.front != card.front || existing.back != card.back
        {
            throw LibraryError("Use the formula or diagram editor in Cardstock to change the sides of this card.")
        }
        if let category = fields["category"] as? String { card.category = category }
        if let tags = fields["tags"] as? [String] { card.tags = tags }
        if let starred = fields["starred"] as? Bool { card.starred = starred }
        if let alternatives = fields["wrong_answers"] as? [String] { card.distractors = alternatives }
        if let explanation = fields["answer_explanation"] as? String { card.answerExplanation = explanation }
        if let reasons = fields["wrong_answer_explanations"] as? [String: String] {
            let options = Set((card.distractors ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            guard reasons.keys.allSatisfy({ options.contains($0) }) else {
                throw LibraryError("Use the exact trimmed text of each wrong answer as its explanation key.")
            }
            card.distractorExplanations = reasons
        }
        if let source = fields["source"] as? String { card.source = source }
        if let hints = fields["hints"] as? [String] { card.hints = hints }
        return card
    }

    func callStudyTool(_ name: String, _ args: JSON) async throws -> JSON {
        let deckID = args["deck_id"] as? String ?? ""
        let offset = args["offset"] as? Int ?? 0
        let limit = args["limit"] as? Int ?? 10
        let confirmed = args["confirmed"] as? Bool == true
        let proposalID = args["proposal_id"] as? String ?? ""
        switch name {
        case "compare_study_guide":
            let all = try db.coverage(of: args["topics"] as? [String] ?? [], in: deckID)
            let gaps = all.filter { $0.status != .matched }
            let topics = args["gaps_only"] as? Bool == true ? gaps : all
            let results: [JSON] = topics.dropFirst(offset).prefix(limit).map {
                [
                    "topic": $0.topic, "status": $0.status.rawValue, "matching_cards": $0.matchingCards,
                    "example_ids": $0.examples, "missing_terms_on_best_match": $0.missingTerms,
                ]
            }
            return [
                "topics": results, "topics_checked": all.count, "possible_gaps": gaps.count,
                "has_more": offset + limit < topics.count, "method": "Term overlap on one card",
            ]
        case "audit_deck":
            let audit = try db.audit(in: deckID, limit: limit, offset: offset)
            let entries: [JSON] = audit.page.map {
                var value: JSON = ["card_id": $0.cardID, "issue": $0.kind.rawValue]
                if let id = $0.otherID { value["compare_with"] = id }
                return value
            }
            let counts = Dictionary(uniqueKeysWithValues: audit.counts.map { ($0.key.rawValue, $0.value) })
            return [
                "cards_scanned": audit.scanned, "issue_counts": counts, "issues": entries,
                "has_more": offset + limit < audit.total,
            ]
        case "study_insights":
            let data = try db.insights(in: deckID)
            let set = args["set"] as? String ?? "summary"
            return Self.report(data, set: set, offset: offset, limit: limit)
        case "check_answer":
            let confidence: Confidence? =
                switch args["confidence"] as? String {
                case "guessing": .guessing
                case "unsure": .unsure
                case "certain": .certain
                default: nil
                }
            let response = args["response"] as? String ?? ""
            let card = try db.card(args["card_id"] as? String ?? "")
            let result = try await db.checkAnswer(
                response, to: card.id,
                multipleChoice: args["multiple_choice"] as? Bool == true,
                allowModel: args["allow_model"] as? Bool ?? true,
                confidence: confidence, hintsUsed: args["hints_used"] as? Int ?? 0,
                draw: try (args["draw_id"] as? String).map(session.draw))
            // Grading can suspend while a local model is running. Never
            // explain an answer using a different revision of the card.
            guard try db.card(card.id) == card else {
                throw LibraryError("The card changed while grading. Ask the question again.")
            }
            return session.assessment(
                result, card: card, response: response, readOnly: readOnly,
                includeExplanations: args["include_explanations"] as? Bool == true)
        case "record_quiz_result":
            guard confirmed, let correct = args["correct"] as? Bool else {
                throw LibraryError("Ask the learner to confirm the score first.")
            }
            return try session.record(args["check_id"] as? String ?? "", correct: correct, in: db)
        case "propose_cards_from_notes":
            var drafts = [AgentDraft]()
            var skipped = 0
            for row in args["sections"] as? [JSON] ?? [] {
                let result = try SourceDrafts(
                    deckID: deckID, source: row["source"] as? String ?? "",
                    text: row["text"] as? String ?? "", category: row["category"] as? String,
                    blankTerms: row["blank_terms"] as? [String] ?? [])
                drafts.append(contentsOf: result.cards.map(AgentDraft.init(new:)))
                skipped += result.skippedLines
                guard drafts.count <= 25 else {
                    throw LibraryError("Propose up to 25 cards per batch. Split the excerpts into smaller groups.")
                }
            }
            guard !drafts.isEmpty else {
                throw LibraryError(
                    "No pairs or selected terms found. Supply term and definition lines, choose blank_terms or draft cards with propose_card_edits."
                )
            }
            var result = try session.stage(db.propose(drafts, in: deckID))
            result["skipped_lines"] = skipped
            return result
        case "propose_card_edits":
            let drafts = try (args["changes"] as? [JSON] ?? []).map { row -> AgentDraft in
                if let id = row["card_id"] as? String {
                    var draft = try db.editDraft(for: id, in: deckID)
                    draft.card = try Self.editedCard(row, in: deckID, existing: draft.card)
                    return draft
                }
                return try AgentDraft(new: Self.editedCard(row, in: deckID))
            }
            return try session.stage(db.propose(drafts, in: deckID))
        case "review_proposal":
            return try session.preview(proposalID, offset: offset)
        case "apply_proposal":
            guard confirmed else {
                throw LibraryError("Show the complete preview and ask the learner for approval first.")
            }
            return try session.apply(proposalID, to: db)
        default: throw LibraryError("Invalid tool.")
        }
    }

    private static func report(_ data: StudyInsights, set: String, offset: Int, limit: Int) -> JSON {
        if set == "summary" {
            let counts = sets.mapValues { data.groups[$0]?.count ?? 0 }
            var result: JSON = [
                "smart_sets": counts, "confusion_pairs": data.pairs.count,
                "formulas": data.formulas.count, "blanks": data.blanks.count, "exam": NSNull(),
            ]
            result["confidence"] = Dictionary(
                uniqueKeysWithValues: data.confidence.map { rating, score in
                    (rating.title.lowercased(), ["correct": score.correct, "attempts": score.attempts])
                })
            if let plan = data.plan {
                let date = plan.plan.target()
                let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
                result["exam"] =
                    [
                        "day": String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0),
                        "days_left": plan.days, "card_count": plan.cardCount, "ready": plan.readyCount,
                        "today_goal": plan.todayGoal, "today_left": plan.todayLeft, "queue_count": plan.queue.count,
                    ] as JSON
            }
            return result
        }
        if set == "confusions" {
            let pairs: [JSON] = data.pairs.dropFirst(offset).prefix(limit).map {
                ["first": $0.first, "second": $0.second, "count": $0.count, "last": $0.latest.ISO8601Format()]
            }
            return ["pairs": pairs, "count": data.pairs.count, "has_more": offset + limit < data.pairs.count]
        }
        let ids: [String]
        switch set {
        case "exam": ids = data.plan?.queue ?? []
        case "formulas": ids = data.formulas
        case "blanks": ids = data.blanks
        default: ids = sets[set].flatMap { data.groups[$0] } ?? []
        }
        return [
            "card_ids": Array(ids.dropFirst(offset).prefix(limit)), "count": ids.count,
            "has_more": offset + limit < ids.count,
        ]
    }
}
