import CardKit
import CloudKit
import SwiftUI
import UniformTypeIdentifiers

enum Page: Hashable {
    case library, today, banks, starred, activity
    case deck(String)

    var deckID: String? {
        if case .deck(let id) = self { return id }
        return nil
    }
}

struct DeckReport: Hashable {
    let deckID: String
    let source: Evidence
    let period: Int
}

#if os(iOS)
    enum LibraryTab: Hashable { case library, progress, search }
#endif

enum Sheet: Identifiable {
    case deck(Deck?)
    case composer
    case card(Flashcard)
    case importing(URL?)
    case exporting(Deck)
    case settings
    case tools(Deck, StudyTool)
    case diagram(Deck, String?)
    case formula(Deck, String?)
    case drafts
    case categorize(Deck, Set<String>)

    var id: String {
        switch self {
        case .deck(let deck): "deck" + (deck?.id ?? "")
        case .composer: "composer"
        case .card(let card): "card" + card.id
        case .importing: "import"
        case .exporting(let deck): "export" + deck.id
        case .settings: "settings"
        case .tools(let deck, _): "tools" + deck.id
        case .diagram(let deck, _): "diagram" + deck.id
        case .formula(let deck, _): "formula" + deck.id
        case .drafts: "drafts"
        case .categorize(let deck, _): "categorize" + deck.id
        }
    }
}

enum Removal: Identifiable {
    case card(Flashcard)
    case deck(Deck)
    case samples
    var id: String {
        switch self {
        case .card(let card): card.id
        case .deck(let deck): deck.id
        case .samples: "samples"
        }
    }
    var title: String {
        switch self {
        case .card: "Delete this card?"
        case .deck(let deck): "Delete “\(deck.name)” and all its cards?"
        case .samples: "Delete all example decks, including any edits?"
        }
    }
}

struct Message: Identifiable {
    let id = UUID()
    let title: String
    let body: String
}

@Observable final class Workspace {
    let library: Library
    var decks: [DeckSummary] = []
    var page: Page? = .library
    #if os(iOS)
        var path: [Page] = []
        var reports: [DeckReport] = []
        var tab: LibraryTab = .library {
            didSet { if tab != .search { browsingTab = tab } }
        }
        // The system search tab is transient. Keep the originating stack intact.
        private(set) var browsingTab: LibraryTab = .library
    #endif
    var sheet: Sheet?
    var studySession: StudySession?
    var isPresenting: Bool { sheet != nil || studySession != nil }
    var toolSession: StudySession?
    var removal: Removal?
    var message: Message?
    var query = ""
    var importing = false
    var revision = 0
    var lastSync: Date?
    var pendingDrafts = 0
    var syncIssue: String?
    private(set) var retryAt: Date?
    var syncing = false
    var cloud: CloudSync?
    private var version = 0
    private var lastRefresh = Date.distantPast
    private var lastAttempt = Date.distantPast
    private var waitingForAccount = false
    #if DEBUG
        var initialDemoReport: String?
    #endif

    #if os(macOS)
        func windowSubtitle(_ detail: String) -> String {
            #if DEBUG
                if CommandLine.arguments.contains("--demo-progress") { return "Temporary Demo · " + detail }
            #endif
            return detail
        }
    #endif

    static let types = ["apkg", "colpkg", "anki2", "anki21", "csv", "tsv", "txt"].compactMap {
        UTType(filenameExtension: $0)
    }

    init() throws {
        #if DEBUG
            if CommandLine.arguments.contains("--demo-progress") {
                library = try DemoLibrary.make()
                if CommandLine.arguments.contains("--demo-math"),
                    let sample = Bundle.main.url(forResource: "Motion", withExtension: "apkg"),
                    let motion = try library.importFile(sample).decks.first
                {
                    refresh()
                    navigate(.deck(motion.id))
                } else {
                    refresh()
                    initialDemoReport = "demo-history"
                    navigate(.deck("demo-history"))
                }
                return
            }
        #endif
        library = try Library()
        try library.installExamplesIfEmpty()
        #if CLOUDKIT
            if StudyIntegration.isUserLibrary(library.url), let bundle = Bundle.main.bundleIdentifier {
                cloud = try CloudSync(url: library.url, identifier: "iCloud." + bundle)
            }
        #endif
        refresh()
    }

    var current: Page {
        #if os(macOS)
            page ?? .library
        #else
            if browsingTab == .progress {
                reports.last.map { Page.deck($0.deckID) } ?? .activity
            } else {
                path.last ?? .library
            }
        #endif
    }

    var selected: DeckSummary? { summary(current.deckID) }
    var due: Int { decks.reduce(0) { $0 + $1.due } }
    var ready: Int { decks.reduce(0) { $0 + $1.ready } }
    var count: Int { decks.reduce(0) { $0 + $1.total } }
    var stars: Int { decks.reduce(0) { $0 + $1.starred } }
    var banks: [DeckSummary] { decks.filter(\.deck.isBank) }
    var hasSamples: Bool { decks.contains { $0.id.hasPrefix("example-") } }

    func summary(_ id: String?) -> DeckSummary? { decks.first { $0.id == id } }

    func navigate(_ target: Page, fromRoot: Bool = false) {
        query = ""
        #if os(macOS)
            page = target
        #else
            if target == .activity {
                reports = []
                tab = .progress
            } else {
                tab = .library
                if target == .library {
                    path = []
                } else if fromRoot {
                    path = [target]
                } else if path.last != target {
                    path.append(target)
                }
            }
        #endif
    }

    func refresh() {
        do {
            version = try library.dataVersion()
            decks = try library.summaries()
            if StudyIntegration.isUserLibrary(library.url) {
                WidgetBridge.refresh(library: library)
                pendingDrafts = SharedDraftInbox.pendingCount
            }
            lastRefresh = .now
            #if os(iOS)
                // A sync or deletion can remove a deck in either stack, including a background tab.
                if let missing = path.firstIndex(where: { $0.deckID != nil && summary($0.deckID) == nil }) {
                    path.removeSubrange(missing...)
                }
                if let report = reports.last, summary(report.deckID) == nil { reports = [] }
            #else
                if current.deckID != nil, selected == nil { navigate(.library) }
            #endif
            revision += 1
        } catch { report(error) }
    }

    func poll() async {
        if StudyIntegration.isUserLibrary(library.url) { pendingDrafts = SharedDraftInbox.pendingCount }
        if (try? library.dataVersion()) != version || Date.now.timeIntervalSince(lastRefresh) >= 60 { refresh() }
        guard cloud != nil, !waitingForAccount else { return }
        let elapsed = Date.now.timeIntervalSince(lastAttempt)
        if let retryAt {
            if Date.now >= retryAt { await sync() }
        } else if elapsed >= 60 || (elapsed >= 3 && syncIssue == nil && (try? library.hasPendingChanges()) == true) {
            await sync()
        }
    }

    func sync(background: Bool = false) async {
        guard let cloud, !syncing, !importing else { return }
        guard !background || !waitingForAccount else { return }
        if let retryAt, retryAt > .now { return }
        retryAt = nil
        waitingForAccount = false
        lastAttempt = .now
        syncing = true
        defer { syncing = false }
        do {
            // A focus change cancels RootView’s polling task. Allow an in-flight
            // CloudKit transaction to finish, including its local acknowledgements.
            try await Task { try await cloud.sync() }.value
            lastSync = .now
            syncIssue = nil
            refresh()
        } catch let issue as CloudAccountIssue {
            waitingForAccount = issue.waitsForSignIn
            syncIssue = issue.localizedDescription
        } catch let error as CKError {
            switch error.code {
            case .notAuthenticated:
                waitingForAccount = true
                syncIssue = CloudAccountIssue.signedOut.localizedDescription
            case .networkFailure, .networkUnavailable:
                syncIssue = "Your changes are saved on this device. Cardstock will try again when you’re online."
            case .quotaExceeded:
                syncIssue = "There isn’t enough iCloud storage to sync. Your changes are saved on this device."
            case .requestRateLimited, .serviceUnavailable:
                if let interval = error.retryAfterSeconds { retryAt = .now.addingTimeInterval(max(1, interval)) }
                syncIssue = "iCloud is busy. Cardstock will retry automatically."
            default: syncIssue = error.localizedDescription
            }
        } catch {
            syncIssue = error.localizedDescription
        }
    }

    func report(_ error: Error) { message = Message(title: "Cardstock", body: error.localizedDescription) }

    func save(_ card: Flashcard) throws {
        try library.save(card)
        refresh()
    }

    func toggleStar(_ card: Flashcard) {
        do {
            var updated = try library.card(card.id)
            updated.starred.toggle()
            try save(updated)
        } catch { report(error) }
    }

    func newCard(in deck: Deck, category: String? = nil) {
        sheet = .card(Flashcard(deckID: deck.id, front: "", back: "", category: category))
    }

    func remove(_ item: Removal) {
        do {
            switch item {
            case .deck(let deck): try library.deleteDeck(deck.id)
            case .card(let card): try library.deleteCard(card.id)
            case .samples: try library.removeExamples()
            }
            refresh()
        } catch { report(error) }
    }

    func start(
        _ mode: StudyMode, deckID: String? = nil, filter: CardFilter = .all, category: String? = nil,
        search: String = ""
    ) {
        do {
            let session = try StudySession(
                library: library, mode: mode, deckID: deckID, filter: filter, category: category, search: search)
            if session.items.isEmpty {
                message = Message(title: "No cards to study", body: "Add some cards or select a different deck.")
            } else {
                studySession = session
            }
        } catch { report(error) }
    }

    func chooseFile() {
        guard !isPresenting else { return }
        sheet = .importing(nil)
    }

    func importFile(_ url: URL) {
        guard !isPresenting, url.isFileURL else { return }
        sheet = .importing(url)
    }

    func export(_ deck: Deck) {
        guard !isPresenting else { return }
        sheet = .exporting(deck)
    }
}
