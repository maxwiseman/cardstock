import CardKit
import Foundation
import Observation

/// View state lives only for the lifetime of the sheet. The target library is
/// opened for writing only by the final Import action.
@Observable final class ImportSession {
    struct ImageRequest {
        let source: URL
        let links: AnkiImageLinks
    }

    var imageRequest: ImageRequest?
    var file: StagedImport?
    var decks: [Deck] = []
    var included = Set<String>()
    var selectedID = ""
    var keepScheduling = true
    var search = ""
    var issue: String?
    var reading = false
    var saving = false
    var suggesting = false
    var fraction = 0.0
    var progressText = ""
    var method: SuggestionMethod = SuggestionMethod.unavailableReason == nil ? .intelligence : .patterns
    var suggested = [String: CategorySuggestions]()
    var edits = [String: String]()
    private var operation: Task<Void, Never>?

    var selected: DeckSummary? { file?.decks.first { $0.id == selectedID } }
    var selection: [Deck] { decks.filter { included.contains($0.id) } }
    var count: Int { file?.decks.filter { included.contains($0.id) }.reduce(0) { $0 + $1.total } ?? 0 }
    var canSave: Bool {
        !saving && !reading && !suggesting && count > 0
            && selection.allSatisfy {
                let name = $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return !name.isEmpty && name.count <= 160
            }
    }
    var allCategories: [String] {
        let custom = edits.values.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return Set(CategorySuggestions.labels + custom).sorted()
    }

    func category(_ card: Flashcard) -> String {
        edits[card.id] ?? suggested[card.deckID]?.values[card.id] ?? card.category ?? ""
    }

    func cancel() {
        if !saving { operation?.cancel() }
    }

    func open(_ url: URL, existing: [DeckSummary], download: AnkiImageLinks? = nil, skipImages: Bool = false) {
        guard !saving, !reading, !suggesting else { return }
        reading = true
        progressText = ""
        fraction = 0
        issue = nil
        operation = Task {
            defer { reading = false }
            do {
                let job = Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    if let download {
                        return try await download.preview(source: url) { done, total in
                            await self.setProgress(done, total, unit: "images")
                        }
                    }
                    return try StagedImport(source: url, detectLinkedImages: !skipImages)
                }
                let preview = try await withTaskCancellationHandler {
                    try await job.value
                } onCancel: {
                    job.cancel()
                }
                try Task.checkCancellation()
                var used = Set(existing.map { $0.deck.name.lowercased() })
                decks = preview.decks.map { summary in
                    var deck = summary.deck
                    deck.icon = deck.coverIcon
                    if url == Bundle.main.url(forResource: "Motion", withExtension: "apkg") {
                        deck.icon = .atom
                        deck.theme = .sky
                    }
                    let original = deck.name
                    var suffix = 2
                    while !used.insert(deck.name.lowercased()).inserted {
                        let ending = " (\(suffix))"
                        deck.name = String(original.prefix(160 - ending.count)) + ending
                        suffix += 1
                    }
                    return deck
                }
                file = preview
                included = Set(decks.map(\.id))
                selectedID = decks.first?.id ?? ""
                search = ""
                keepScheduling = true
                edits.removeAll()
                suggested.removeAll()
            } catch let links as AnkiImageLinks {
                imageRequest = ImageRequest(source: url, links: links)
            } catch is CancellationError {} catch { issue = error.localizedDescription }
        }
    }

    func categorize() {
        guard let file, !saving, !suggesting, !reading else { return }
        let id = selectedID
        let method = self.method
        issue = nil
        suggesting = true
        fraction = 0
        progressText = "Reading cards…"
        operation = Task {
            defer { suggesting = false }
            do {
                let result = try await file.suggest(in: id, method: method) { done, total in
                    await self.setProgress(done, total)
                }
                try Task.checkCancellation()
                suggested[id] = result
            } catch is CancellationError {} catch { issue = error.localizedDescription }
        }
    }

    private func setProgress(_ done: Int, _ total: Int, unit: String = "cards") {
        fraction = Double(done) / Double(max(1, total))
        progressText = "\(done) of \(total) \(unit)"
    }

    func save(into model: Workspace) {
        guard canSave, let file else { return }
        model.importing = true
        saving = true
        issue = nil
        let url = model.library.url
        let chosen = selection
        let retain = keepScheduling
        var categories = edits
        for deck in chosen {
            if let report = suggested[deck.id] { categories.merge(report.values) { edit, _ in edit } }
        }
        let overrides = categories
        operation = Task {
            defer {
                model.importing = false
                saving = false
            }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try file.save(to: url, selected: chosen, categories: overrides, keepScheduling: retain)
                }.value
                model.refresh()
                model.sheet = nil
                if result.decks.count == 1, let first = result.decks.first {
                    model.navigate(.deck(first.id))
                } else {
                    model.navigate(.library)
                }
                model.message = Message(
                    title: "Imported \(result.count) \(result.count == 1 ? "card" : "cards")",
                    body: result.decks.prefix(5).map(\.name).joined(separator: ", ")
                        + (result.decks.count > 5 ? " and \(result.decks.count - 5) more decks" : ""))
            } catch { issue = error.localizedDescription }
        }
    }
}
