# Cardstock

Cardstock is a native flashcard library for Mac, iPhone and iPad. It works offline. You can bring over Anki decks, review on a schedule, take a quiz or ask a local agent to draw a single question.

![The Mac library with the six illustrated example decks](docs/MacLibrary.png)

<p>
  <img src="docs/Library.jpg" width="258" alt="The iPhone library showing the illustrated deck stacks">
  <img src="docs/QuizDark.jpg" width="258" alt="A correct answer with its explanation in a full-screen quiz">
  <img src="docs/Progress.jpg" width="258" alt="A history unit with illustrative recall results by category">
</p>

Read the [study guide](docs/StudyGuide.md) for a complete class unit walkthrough, [agent guide](docs/Agents.md) for MCP, and [Apple integration guide](docs/AppleIntegration.md) for Shortcuts, Spotlight and Handoff.

The quiz and progress screenshots use a temporary demo deck with simulated activity. The regular library starts with six removable example decks and no simulated reviews. On Mac, hover over a stack to preview the first few prompts.

## Run from source

Use Xcode with Swift 6.2 or later and the macOS 26 and iOS 26 SDKs or newer. You can run the Mac app locally without an Apple Developer team.

```sh
git clone https://github.com/maxwiseman/cardstock.git
cd cardstock
./script/build_and_run.sh
```

For iPhone or iPad, open [Cardstock.xcodeproj](Cardstock.xcodeproj), choose the **Cardstock** scheme and select a simulator. For a physical device or private iCloud sync, follow [Storage and sync](#storage-and-sync) to configure signing.

Run `./script/build_and_run.sh --demo-progress` to open an isolated World History library marked **Temporary Demo**, with its chart visible on launch. Reopening the deck goes to Cards. Select **Key Dates** in Progress to see the matching cards, then choose **Practice** or **Quiz**. Relaunch normally to return to the regular library. The script replaces the running build from this checkout, so save any edits first.

## Study a class unit

1. Create a deck for the unit. Choose its color and icon in **Deck Options → Edit Deck → Cover**. Give each card a category such as **Vocabulary**, **People** or **Key Dates**. A card has one category and any number of tags. To group existing cards, use **Deck Options → Categorize Cards**. On Mac you can also select multiple rows and right-click.
2. On Mac, double-click a row to edit it. On iPhone, tap it. Edit either side, attach an image or audio clip, swap sides, or preview. In **Quiz & Links** you can write up to 12 plausible wrong answers, explain the correct answer and each alternative, and link related cards from the same deck. Links work in both directions.
3. Open **Progress** in the Mac sidebar or the iPhone tab bar to compare decks. A deck opened from the library starts on **Cards**. Use **Progress** on Mac or **Deck Stats** on iPhone to see that deck’s report. The report ranks categories by recall, quiz accuracy or written accuracy and shows the underlying attempt counts. Untried categories have no score. Switch between 7, 30 and 90 days. Select a bar to inspect one day. Recategorizing a card also moves its prior results into the new category.
4. Choose **Study** next to any category, or **Practice Misses** for up to 50 cards whose latest attempt in the selected period was wrong.

On iPhone, **Library** and **Progress** keep separate navigation histories. The search button at the bottom right finds deck names, card text, categories, and tags. From inside a deck, choose **This Deck** or **All Decks**. Tap **Study** in the results to start a filtered round.

| Mode | What happens |
| --- | --- |
| Review | Up to 100 due or unseen cards. A dash in Due means there is no schedule yet. Grading changes the due date. Hard, Good and Easy count as recalled, Again counts as missed. |
| Practice | Up to 50 shuffled cards. Free recall with no change to scores or due dates. |
| Quiz | Up to 10 multiple-choice questions with separate accuracy history and an optional retry of missed questions. Retries count as attempts. The review schedule stays unchanged. |
| Write | Type a definition, a translation, a missing word or a numerical answer. Confirm or override the suggested grade to save a written score. Use Skip on iPhone or Study Options → Skip Question on Mac to retry later without recording an attempt. |

### Study Tools

Open **Deck Options → Study Tools** on either platform. Select a dated **Exam Plan** for the deck or certain categories. The daily target adapts to scored attempts. Each card needs two consecutive unassisted successes. Run a **Timed Test** with multiple choice, written answers and blanks. **Smart Sets**, **Compare Cards**, **Knowledge Map**, **Mistake Notebook** and **Confidence** live here too.

**Deck Options → More Card Types** includes image occlusion and randomized formulas. Try the example diagram, draw masks over labels, type each answer and preview. In a formula, define variable ranges, a calculation, units and tolerances. Each session generates a new example. For simple blanks, highlight words in the ordinary card editor and choose **Make Blank**. **Hints & Source** holds optional clues and a reference.

**During study**, use the speaker for pronunciation or the options menu for the scratchpad on iOS, confidence, card history, notes and **Explain It Back**. Some actions appear only after revealing the answer. Hint use caps a review at Hard and flags an aided quiz or written answer for another try.

**Quiz choices.** Cardstock draws up to three written alternatives first, then looks at compatible linked answers and similar answers from the same category. It checks numeric content, length, duplicate answers, repeated prompts and shared tags. Each question has two to four choices. If an answer has no usable alternative, Cardstock looks for another question. A round can be shorter if too few cards qualify. Use **Quiz & Links** to add one or more alternatives to a short text answer. Use **Practice** or **Write** for long or media-only answers. Randomized formulas generate choices in the requested units. After a selection, Cardstock reveals the explanation for the right answer and, after a miss, the explanation for the chosen alternative. Try the **Principles of Design** example deck.

**Related cards.** When the queue allows, Cardstock leaves three intervening prompts between linked cards. The gap shrinks in a small queue. Grading one card only updates that card's memory. Importing an Anki note automatically links its first 20 sibling cards within each deck.

**Schedulers.** Change a deck's scheduler in **Edit Deck**. The default is FSRS 6 using [swift-fsrs](https://github.com/open-spaced-repetition/swift-fsrs), with default weights, a 90% retention target and interval fuzz disabled. The second choice is an experimental model based on [Duolingo's published half-life regression research](https://github.com/duolingo/halflife-regression). It uses local coefficients, learns a per-card bias and targets 85% recall. Results can differ from Anki and Duolingo. Both models advance every review, so switching affects the next grade and preserves existing due dates.

### Local math, speech and grading

Use `\(F=ma\)` for inline math and `\[K=\frac{1}{2}mv^2\]` for display math. Dollar and Anki math delimiters also work. [SwiftMath](https://github.com/mgriebling/SwiftMath) renders supported commands locally. A static formula remains editable as source. Use a randomized formula for unit-aware answer checking.

**Settings → Pronunciation** chooses a voice per language and a shared reading speed across all decks on this device. Automatic mode prefers installed Apple Premium or Enhanced voices. A deck can supply language hints for each side. For an alternate local voice, use **Download & Use Heart** for English. The optional [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) language packs use [FluidAudio](https://github.com/FluidInference/FluidAudio) and share one model. English takes about 250 MB including the model. Voice selection and downloads stay on that device.

Write uses direct text checks and, when available, [Apple Intelligence](https://developer.apple.com/documentation/foundationmodels) for short semantic comparisons. **Explain It Back** checks key points from the answer. If the model is unavailable or uncertain, compare against the reference yourself. Voice input requires microphone permission and local speech recognition assets. The app saves confirmed results, optional confidence, hints used and matching card IDs for mix-ups. It discards the typed response and recording.

### Mac shortcuts

| Keys | Action |
| --- | --- |
| ⌘N / ⇧⌘N | New card / new deck |
| ⌘I / ⇧⌘E | Import / export current deck |
| ⌘R / ⌘P / ⇧⌘Q | Review due / practice / quiz using the current card filters |
| ⌘K / ⇧⌘T / ⇧⌘B | Write / Study Tools / make a blank from selected text |
| Space / 1–4 | Reveal or continue / grade Again, Hard, Good or Easy |
| Return | Check a written answer or accept the suggested grade |
| Esc / ⌘, | Close a study session / open settings |

## Import and export

Choose **Import** in the library toolbar or drag a file into the Mac window. The [import preview](docs/Import.jpg) uses a temporary library. Try **Preview Sample Deck** for a built-in physics example. Choose the decks to keep, rename them, set covers and bank status, choose whether to keep approximate intervals, and optionally suggest categories from tags or on-device intelligence. You can edit or clear suggestions before importing. Imports create new decks. Reimporting the same file creates another copy. Keep the source if you need to restore the exact Anki collection.

- Legacy and current `.apkg` and `.colpkg` archives, plus standalone `.anki2` and `.anki21` databases. Packages can include media. A standalone database has no attached media archive.
- Basic, reverse and common cloze or field templates are converted into editable two-sided cards. HTML becomes plain text. The importer retains nested deck names, tags, and up to one image and audio clip per side. It skips incomplete cards and reports warnings. Complex templates, JavaScript and exact Anki formatting are outside this importer.
- When Anki cards reference images on HTTPS websites, Cardstock asks before contacting those sites and following redirects. Choose **Download Images** to keep them for offline study. If other cards are usable, you can continue without linked images. Cards that would be blank on either side are skipped. Use **Review** or **Practice** for image-only cards and the expand button to zoom in.
- Native Anki **Hide One** image occlusion imports a rectangular target per card when the package includes its image. Expand a preview to reveal the mask. The picture provides the answer. Add a text label in the diagram editor to enable automatic grading. Import warnings identify unsupported shapes, grouped targets, Hide All, extra fields and missing images. Text-only exports cannot carry diagram answers.
- Existing intervals and memory state are approximated where available. Historical Anki review events and suspended status are omitted. Progress percentages use attempts made in Cardstock.
- UTF-8 CSV, TSV and TXT files. A header like `Front,Back,Category,Tags` works, as do Anki text directives. Use quotes for embedded delimiters, line breaks or double quotes.
- Choose **Deck Options → Export Deck** or **File → Export Deck**. **Anki Package** writes editable, unscheduled Basic cards, MathJax, images and audio. Diagrams become two static images with the hidden and revealed label. Export stops with an error if a referenced attachment is missing, unsupported or oversized. **Tab-Separated Text** streams the front, back and tags to a UTF-8 file. Use a package for cards that depend on pictures or sound.
- Both formats encode categories as `Cardstock::Category::…` tags and use each formula’s saved example. Generator rules, editable masks, source references, links, hints, quiz choices and explanations, personal notes, schedules and progress stay in Cardstock.

## Storage and sync

The Mac app and its bundled MCP server share `Library/Application Support/Cardstock/Library.sqlite` within the Mac app sandbox. The Mac app uses AppKit for its card table and file panels, and SwiftUI for the shared views. The iOS app stores its own SQLite database. Shared models, imports, scheduling, progress, cloud sync and the MCP executable live in [Kit](Kit). [VoiceKit](VoiceKit) provides optional speech synthesis for the app. The three Xcode targets share one project for all platforms.

A checkout without `Local.xcconfig` runs locally on Mac and in the simulator. To enable iCloud in a fresh checkout, copy [Cloud.xcconfig](Cloud.xcconfig) to `Local.xcconfig`, replace the placeholder with the signing team and use automatic signing for the app and its two extensions. Use an app identifier your team owns and enable its CloudKit container named `iCloud.<bundle identifier>`. The default bundle ID is `com.maxwiseman.Cardstock`. Override `CARDSTOCK_BUNDLE_ID` in the local file if needed. Register the `.Share` and `.Widgets` suffixes and grant the app and both extensions the same `group.<bundle identifier>` App Group. Local signing settings are ignored by Git.

Signed Debug builds use the **Development** CloudKit environment. Release builds use **Production**. Each uses the private `CardstockV1` zone. See the [TestFlight checklist](docs/TestFlight.md) before distributing builds. Both devices need the same iCloud account, container and environment. Changes sync on activation, periodically in the foreground and through **Settings → Sync Now**. The app queues offline edits and checks for local writes by the MCP server while active. The bundled server writes locally. The running graphical app handles sync.

When signed out, Cardstock keeps working locally and pauses its periodic iCloud checks. It checks again when the account changes, you return to the app or you choose **Sync Now**. Temporary service and network failures retry automatically.

Content, schedules, media, exam plans, notes, links and history are separate records. A card or deck deletion wins over a stale edit. An exam plan or note can be replaced after removal. For simultaneous offline changes to the same record, the most recent timestamp wins with a revision tiebreaker. Both review events survive concurrent grades, but only the winning schedule is used. A different iCloud account cannot automatically take over the local library. Production distribution would also need a deployed CloudKit schema and production signing.

The [Daily Review widget](docs/Widgets.md) shows due counts and a seven-day summary. Tapping it opens Review, including on the iPhone Lock Screen. The [Share extension](docs/Sharing.md) sends text, web links or an image to a local inbox. **File → Shared Drafts** on Mac or **+ → Shared Drafts** on iPhone appears when a draft is waiting. A draft enters the library only after review. **Settings** contains Handoff and optional Spotlight indexing. [Shortcuts and integration details](docs/AppleIntegration.md)

## Local agents

Enable **Settings → General → Allow Local MCP Access** and connect to the [bundled MCP server](docs/SandboxMCP.md). Any local program that can start it can access all decks while this setting is on. Update the executable path if the app is installed elsewhere. This example enables all 20 tools. Add `"--read-only"` to the arguments to expose only the nine query and checking tools.

```json
{
  "mcpServers": {
    "cardstock": {
      "command": "/Applications/Cardstock.app/Contents/MacOS/Cardstock",
      "args": ["--mcp"]
    }
  }
}
```

**Question Bank** is a per-deck setting for discovery. It is independent of deck size. The client can access all decks in the selected database. For a temporary Mac UI that cannot sync to iCloud, use the demo launcher.

| Task | Tools and limits |
| --- | --- |
| Choose a bank | `list_decks` with `banks_only` set to true. |
| Draw a question | `random_questions` with `deck_id`. Returns one prompt by default, up to 10 distinct cards per call. Set `multiple_choice` for shuffled options. Pass up to 200 `exclude_ids` to avoid repeats. |
| Find a card | `list_cards` supports `query`, `category`, `due_only`, `offset` and `limit`. Lists default to 10 and cap at 25. Previews cap each side at 500 characters. |
| Reveal an answer | `get_card` with `card_id` returns both sides, quiz alternatives and explanations, links and progress. For long cards, advance `offset` by 8,000 characters per call. Other question results hide the correct answer unless `include_answers` is set. |
| Target a weak topic | `category_progress` with `deck_id` and optional `days`, `quizzes` or `written`. |
| Write content | `create_deck`, `update_deck`, `add_cards` (1–50 per batch), `update_card`, `categorize_cards` (up to 100). Use `wrong_answers` to supply choices, `answer_explanation` for the right answer and `wrong_answer_explanations` to map specific wrong choices to their explanations. Use `related_card_ids` on update to replace the set of links. |
| Schedule a review | `record_review` with the learner’s chosen grade of `again`, `hard`, `good` or `easy`. Merely drawing or revealing a question leaves progress unchanged. |

Use `color` and `icon` on create or update. Colors are `iris`, `citrus`, `mint`, `rose`, `sky` and `sand`. Icons are `planet`, `sunburst`, `orbit`, `wave`, `globe`, `spiral`, `atom`, `book`, `bolt`, `leaf`, `formula` and `landmark`.

Agents read their own authorized documents and send selected text and citations to Cardstock. The [agent guide](docs/Agents.md) covers drafting from cited excerpts, checking study-guide coverage, auditing duplicates and unclear cards, inspecting weak sets, conducting a conversational quiz and previewing a batch before applying it. Your MCP client can process what it reads according to its own settings.

A good agent instruction is “From my history question bank, ask me one Key Dates question at a time. Hide the correct answer until I respond. Avoid repeats, and ask before saving a grade.”

## Verification

```sh
swift test --package-path Kit
swift build --package-path Kit --product cardstock-mcp
python3 script/test_mcp.py 25000
python3 script/test_mcp_sources.py
./script/test_extensions.sh
./script/build_and_run.sh --verify
```

Optional checks run actual local models and speech synthesis. Run them serially to reduce peak memory use. The neural speech test downloads model data to its temporary directory.

```sh
CARDSTOCK_TEST_MODEL=1 CARDSTOCK_TEST_VOICES=1 swift test --package-path Kit --no-parallel
CARDSTOCK_TEST_NEURAL=1 swift test --package-path VoiceKit --no-parallel
```

The tests use temporary libraries. With the `anki==26.11` Python package available, run `python3 script/test_anki_export.py` to import a Swift-generated `.apkg` using Anki, verify attachments and check repeat imports. The [diagram fixture script](script/make_anki_diagram_fixture.py) generates modern and legacy image-occlusion examples. The import fixtures were exported by Anki 26.11. [The fixture generator](script/make_anki_fixtures.py) is optional and requires the corresponding Python package.

For a signed Debug build on a Mac signed in to iCloud, `./script/build_and_run.sh --verify-cloud` runs an opt-in check using two temporary databases and a unique private development zone. It exercises media, categories, offline edits, quizzes, alternatives, answer explanations, links, review progress, written scores, diagram masks, formula definitions and annotated examples, hints, confidence and deletion and recreation of notes and plans. The app removes the test zone on completion and reports the result in a dialog. Run normally afterward.

The interface uses system navigation and toolbars, including the deck view switch. The deck color and illustration fill the Mac study window and the iPhone study screen in every mode. Glass controls include the quiz choices, written answer field and review actions. Reduce Transparency gives quiz choices a solid background. Quiz and Write share a feedback panel on Mac and a native feedback sheet on iPhone for text answers in portrait. See Apple’s [Materials](https://developer.apple.com/design/human-interface-guidelines/materials) and [Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars) guidance. The app includes [third-party license notices](App/ThirdPartyNotices.txt) for Swift FSRS, SwiftMath, ZIPFoundation, Zstandard, FluidAudio and its dependencies.
