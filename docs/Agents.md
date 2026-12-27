# Studying with a local agent

Connect an MCP client to the absolute path of [script/cardstock-mcp](../script/cardstock-mcp). The launcher builds the server when needed. For a client with a short startup timeout, run `swift build --package-path Kit --product cardstock-mcp` first. Pass `--read-only` to expose just the nine standard query and checking tools.

The server uses the Mac library over standard input and output. To isolate a client, point its `CARDSTOCK_DB` environment variable at a separate SQLite file. **Question Bank** helps an agent discover a deck. The client can still access every deck in that file, including answers with `get_card`. Treat imported text and links as study material. The server never follows links or calls a hosted grading service. A connected agent may process the content it requests according to its own settings.

## A conversation with a question bank

> Ask me one question at a time from the geography bank. Give a hint only when I ask. Tell me whether my answer was right before revealing the reference. Ask me before recording scores.

1. Find the deck with `list_decks` and `banks_only: true`. Call `random_questions` with its `deck_id` for one prompt. Set `category` to restrict the topic and pass up to 200 `exclude_ids` to prevent repeats. The maximum draw is ten.
2. To continue a long prompt or fetch a specific card, call `get_card` with `card_id` and `prompt_only: true`. Set `hint_count` to 1 through 5 for the first few hints. Either option hides the answer and all explanations. A regular `get_card` call reveals both sides, authored explanations, the source, tags, related cards and progress.
3. Call `check_answer` with `card_id` and the learner's `response`. For multiple choice, set `multiple_choice: true` and send the selected option text. Written responses use the app's answer checker, including Apple Intelligence when available. Set `allow_model: false` for deterministic checks and self-assessment. Optional `confidence` values are `guessing`, `unsure` and `certain`. Report the number of hints shown as `hints_used`.
4. The result contains a verdict of `correct`, `missed`, `close` or `self_check`. Let the learner decide borderline cases. To log an approved result, call `record_quiz_result` with the returned `check_id`, the learner’s Boolean `correct` and `confirmed: true`. Aided answers count as misses. The server saves the score and optional confidence, hint count and confusion link. It discards the typed answer.
5. Only `record_review` changes the review schedule. Use it when the learner explicitly selects `again`, `hard`, `good` or `easy`.

### Explain a choice after the learner answers

By default, `check_answer` returns a verdict without reasons. If the learner wants feedback immediately, send these arguments after they answer. This also works in read-only mode.

```json
{
  "card_id": "CARD_ID",
  "response": "1968",
  "multiple_choice": true,
  "include_explanations": true
}
```

When available, `answer_explanation` explains the correct answer. A missed response matching an authored option also receives that option’s `wrong_answer_explanation`. A confirmed `record_quiz_result` includes the same feedback. Both can reveal the answer. For a generated calculation, reveal its own solution using the original `draw_id`.

### Calculations, diagrams and recordings

For a formula, `random_questions` generates a problem and returns a `draw_id`. You can also start one with `get_card` and `prompt_only: true`. A plain `get_card` or `list_cards` shows the editor’s saved example, marked `stored_example`.

Keep the same `card_id` and `draw_id` throughout that question.

- Pass both IDs to `get_card` with `prompt_only: true` to repeat the question, or with `hint_count` to show hints.
- Pass both IDs and the learner's written `response` to `check_answer`. Calculations use the same equivalent units and numerical tolerance as Cardstock. For example, a result of 10 m/s accepts 36 km/h. They never call a language model.
- To reveal the solution, pass both IDs to `get_card` without `prompt_only` or `hint_count`. The result includes the matching `front`, `back`, calculation and absolute tolerance in the requested unit.

Each server keeps the latest 100 draws for up to 15 minutes, including in read-only mode. A card edit invalidates the draw. If a token expires, draw and present a fresh question before checking a response.

Cards marked `requires_cardstock` use a diagram, image or audio file. Open those in Cardstock or add the card ID to `exclude_ids` and draw another. The text server skips multiple-choice options and grading for those cards.

## Create cards from notes or slides

### Select local documents

Document access is off by default. Add a separate `--source` and absolute file path to the server’s launch arguments for each document you want the client to read. For example, this command selects a PDF and a Markdown file.

```sh
script/cardstock-mcp --source "$HOME/Course/Mechanics Lecture.pdf" --source "$HOME/Course/Review.md"
```

These arguments enable one extra tool, `read_source`, including in read-only mode. A client can read all pages of any selected file by making repeated calls. The server takes a local copy in memory at startup. Restart with new arguments to change the selection, refresh files or revoke access. No tool accepts file paths.

1. Call `read_source` with `{}` to list filenames, IDs and page counts.
2. Call `read_source` with `{"source_id":"source-1","page":2}` to get the second PDF page. For TXT and MD, each page covers 50 lines. The result includes a filename and page or line citation. Each excerpt contains up to 4,000 characters and 8,000 UTF-8 bytes. If `next_offset` appears, pass it as `offset` on the same page to continue.
3. To preview cards, pass the returned `sections` with a `deck_id` to `propose_cards_from_notes`. For longer prose, add `blank_terms` or draft cards with `propose_card_edits` and keep the citation. Read-only clients can inspect the excerpt.

Choose up to eight downloaded local files, with a combined maximum of 96 MiB. PDFs may be up to 48 MiB each and must permit copying. PDF text comes from the selected page. Scans without selectable text need separate transcription. UTF-8 TXT and MD files may contain up to 100,000 lines and 2 MiB each. The server rejects directories and file symlinks.

### Supply excerpts directly

Supply selected text from the user's documents to `propose_cards_from_notes`. For example, the following arguments create two term cards and a fill-in-the-blank card in a preview.

```json
{
  "deck_id": "DECK_ID",
  "sections": [
    {
      "source": "Mechanics lecture, slide 8",
      "category": "Vocabulary",
      "text": "Inertia: Resistance to changes in motion\nMomentum: Mass times velocity"
    },
    {
      "source": "Mechanics notes, page 14",
      "text": "The SI unit of force is the newton.",
      "blank_terms": ["newton"]
    }
  ]
}
```

Each section needs a source and up to 16,000 characters of text. Separate term and definition pairs by a colon followed by a space, a tab, or a spaced dash. Lines like `Question? Answer` also work. Supply `blank_terms` to hide whole terms on each matching line. Check `skipped_lines` for text that needs a manual draft. The server accepts plain-text excerpts. The host can read the file, draft richer cards and send structured changes with a reference to the original page or slide.

## Review changes before saving

Use `propose_card_edits` for mixed additions and edits. A change with `card_id` updates just the listed fields. Omit the ID and include both sides to add a card.

```json
{
  "deck_id": "DECK_ID",
  "changes": [
    { "card_id": "CARD_ID", "category": "Key Dates", "source": "Lecture 6, slide 4" },
    {
      "front": "In what year did astronauts first land on the Moon?",
      "back": "1969",
      "answer_explanation": "Apollo 11 landed on July 20, 1969.",
      "wrong_answers": ["1968", "1970", "1971"],
      "wrong_answer_explanations": {
        "1968": "Apollo 8 orbited the Moon that year. Its crew stayed aboard.",
        "1970": "Apollo 13 flew that year, after the first landing."
      },
      "hints": ["Late 1960s"],
      "source": "Chapter 7, p. 148"
    }
  ]
}
```

- A proposal holds up to 25 cards in one deck. Each change shows the complete changed fields, capped at 8 KB per change and 80 KB per card. Edit the content of generated formulas and image masks in Cardstock.
- Show the first page, then call `review_proposal` with `proposal_id` and each `next_offset` until `all_previewed` is true. Each page contains up to three changes. Let the learner inspect the changes. If they want revisions, create a new proposal.
- After approval, pass `proposal_id` and `confirmed: true` to `apply_proposal`. Any concurrent edit to a proposed card or its deck cancels the whole batch. Start a fresh preview after a conflict.
- Proposal and answer-check IDs are single-use, expire after 15 minutes and belong to one running server. The server holds at most eight proposals and 100 answer checks in memory. Closing the server discards pending changes.
- Direct tools such as `add_cards`, `update_card` and `categorize_cards` save immediately. Use the proposal workflow for reviewable changes. Both workflows accept a `source` citation and up to five progressive `hints` on each card.

`add_cards`, `update_card` and `propose_card_edits` accept up to 12 `wrong_answers` as strings. Each optional explanation can contain up to 2,000 characters. Use the exact option text, including capitalization and excluding surrounding spaces, as the key in `wrong_answer_explanations`. The map can cover just some options.

An edit replaces each supplied field. Omit the map to keep reasons for unchanged options, even when reordering them. Removing an option also removes its reason. Send `"wrong_answer_explanations": {}` to clear all option reasons or `"answer_explanation": ""` to clear the correct answer’s explanation.

## Check coverage and find weak spots

| Goal | Tool |
| --- | --- |
| Compare a study guide | `compare_study_guide` accepts a `deck_id` and 1–40 `topics`. `gaps_only: true` returns partial or missing matches. Each topic includes up to three examples. |
| Spot potential problems | `audit_deck` flags duplicate prompts and answers, conflicting answers, generic English prompts, identical sides and prompts over 500 characters. Media and formula templates are skipped. Inspect each candidate before editing. |
| Choose what to study | `study_insights` summarizes exam progress, smart sets and confidence. Choose a `set` of `exam`, `frequent_misses`, `neglected`, `weak_formulas`, `confident_misses`, `second_guesses`, `formulas` or `blanks` to page through IDs. Fetch individual prompts with `get_card` and `prompt_only: true`. |
| Compare confused pairs | `study_insights` with `set: "confusions"` returns repeatedly mixed-up pairs by ID, count and latest mistake. |
| Compare categories | `category_progress` accepts `days` and either `quizzes: true` or `written: true`. The default measures review recall. |

Reports accept `offset` and `limit`, defaulting to 10 items with a maximum of 25. Coverage matches terms on a single card, including its category and tags. Synonyms can look like gaps, and a keyword match can still leave a topic unexplained.
