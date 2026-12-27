import AppIntents
import CardKit
import Foundation

nonisolated struct StudyDeckEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Deck"
    static let defaultQuery = StudyDeckQuery()

    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

nonisolated struct StudyDeckQuery: EntityStringQuery {
    private func choices() throws -> [StudyDeckEntity] {
        let url = Library.defaultURL
        guard StudyIntegration.isUserLibrary(url), FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try SpotlightSource(url: url).decks().map { StudyDeckEntity(id: $0.id, name: $0.name) }
    }

    func entities(for identifiers: [String]) async throws -> [StudyDeckEntity] {
        let lookup = Dictionary(uniqueKeysWithValues: try choices().map { ($0.id, $0) })
        return identifiers.compactMap { lookup[$0] }
    }

    func entities(matching string: String) async throws -> [StudyDeckEntity] {
        try choices().filter { string.isEmpty || $0.name.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [StudyDeckEntity] {
        try Array(choices().prefix(16))
    }
}

struct ReviewFlashcardsIntent: AppIntent {
    static let title: LocalizedStringResource = "Review Cards"
    static let description = IntentDescription("Review due cards, followed by new cards, in Cardstock.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor func perform() async throws -> some IntentResult {
        StudyRequests.shared.open(.review)
        return .result()
    }
}

struct PracticeDeckIntent: AppIntent {
    static let title: LocalizedStringResource = "Practice Deck"
    static let description = IntentDescription("Practice a deck without changing its review schedule.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Deck") var deck: StudyDeckEntity
    static var parameterSummary: some ParameterSummary { Summary("Practice \(\.$deck)") }

    @MainActor func perform() async throws -> some IntentResult {
        StudyRequests.shared.open(.practice(deck.id))
        return .result()
    }
}

nonisolated struct CardstockShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ReviewFlashcardsIntent(),
            phrases: ["Review cards in \(.applicationName)", "Review my \(.applicationName) cards"],
            shortTitle: "Review Cards", systemImageName: "rectangle.stack")
        AppShortcut(
            intent: PracticeDeckIntent(),
            phrases: ["Practice a deck in \(.applicationName)"],
            shortTitle: "Practice Deck", systemImageName: "rectangle.on.rectangle")
    }
}
