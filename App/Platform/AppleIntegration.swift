import CardKit
import CoreSpotlight
import SwiftUI
import UniformTypeIdentifiers

nonisolated enum StudyIntegration {
    static let handoffType = "com.maxwiseman.Cardstock.study"
    static let handoffKey = "continueStudyWithHandoff"
    static let mcpKey = "allowLocalMCP"
    static let searchKey = "showCardsInSpotlight"
    static let domain = "com.maxwiseman.Cardstock.cards"
    static let itemPrefix = domain + ":"

    // Never publish the isolated demo, a test DB or a CLI-specified library.
    static func isUserLibrary(_ url: URL) -> Bool {
        url == Library.defaultURL && !CommandLine.arguments.contains("--demo-progress")
            && (ProcessInfo.processInfo.environment["CARDSTOCK_DB"] ?? "").isEmpty
    }

    static func valid(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 200 && !id.contains(where: \.isNewline)
    }
}

/// Handoff advertises only stable IDs. The destination looks them up in its
/// own local library, including for a cold launch after a cloud sync.
struct StudyReference: Equatable {
    let deck: String
    let card: String?

    init?(_ workspace: Workspace) {
        if let session = workspace.studySession ?? workspace.toolSession {
            guard let visible = session.current?.card else { return nil }
            deck = visible.deckID
            card = visible.id
        } else {
            guard workspace.sheet == nil else { return nil }
            #if os(iOS)
                guard workspace.tab != .search else { return nil }
            #endif
            guard let selection = workspace.selected else { return nil }
            deck = selection.id
            card = nil
        }
    }

    init?(_ activity: NSUserActivity) {
        guard activity.activityType == StudyIntegration.handoffType,
            let info = activity.userInfo, let id = info["deck"] as? String, StudyIntegration.valid(id)
        else { return nil }
        deck = id
        if let value = info["card"] {
            guard let id = value as? String, StudyIntegration.valid(id) else { return nil }
            card = id
        } else {
            card = nil
        }
    }

    func write(to activity: NSUserActivity) {
        var info = ["deck": deck]
        info["card"] = card
        activity.title = "Continue studying"
        activity.isEligibleForHandoff = true
        activity.isEligibleForSearch = false
        activity.isEligibleForPublicIndexing = false
        #if os(iOS)
            activity.isEligibleForPrediction = false
        #endif
        activity.userInfo = info
        activity.requiredUserInfoKeys = Set(info.keys)
    }
}

/// Foreground intents can run before the first SwiftUI scene is ready.
/// Keep the most recent navigation request until all modal work is done.
@MainActor @Observable
final class StudyRequests {
    static let shared = StudyRequests()
    enum Destination {
        case review
        case practice(String)
        case handoff(StudyReference)
        case search(String)
    }
    struct Request: Identifiable {
        let id = UUID()
        let destination: Destination
    }
    private(set) var pending: Request?

    func open(_ destination: Destination) { pending = Request(destination: destination) }

    func readyID(in workspace: Workspace, handoff: Bool) -> UUID? {
        guard let pending, workspace.canOpenStudyRequest else { return nil }
        // Handoff can arrive before the foreground task starts the initial sync.
        // Open local items immediately, but give a missing one that first chance
        // to arrive. An offline or signed-out result also releases the request.
        if handoff, case .handoff(let reference) = pending.destination,
            workspace.cloud != nil, workspace.lastSync == nil, workspace.syncIssue == nil
        {
            guard workspace.summary(reference.deck) != nil else { return nil }
            if let card = reference.card, (try? workspace.library.card(card)) == nil { return nil }
        }
        return pending.id
    }

    func deliver(_ id: UUID, to workspace: Workspace, handoff: Bool, search: Bool) {
        guard let pending, pending.id == id, workspace.canOpenStudyRequest else { return }
        self.pending = nil
        do {
            switch pending.destination {
            case .review:
                workspace.refresh()
                if workspace.ready > 0 { workspace.start(.review) } else { workspace.navigate(.today, fromRoot: true) }
            case .practice(let deck):
                _ = try workspace.library.deck(deck)
                workspace.navigate(.deck(deck), fromRoot: true)
                workspace.start(.practice, deckID: deck)
            case .handoff(let reference):
                guard handoff else { return }
                _ = try workspace.library.deck(reference.deck)
                if let id = reference.card {
                    let card = try workspace.library.card(id)
                    guard card.deckID == reference.deck else { throw LibraryError("This card moved.") }
                    // Never transfer an answer, typed input, a running timer
                    // or permission to grade a card on the learner's behalf.
                    let session = try StudySession(
                        library: workspace.library, mode: .practice,
                        deckID: reference.deck, ids: [id])
                    workspace.navigate(.deck(reference.deck), fromRoot: true)
                    workspace.studySession = session
                } else {
                    workspace.navigate(.deck(reference.deck), fromRoot: true)
                }
            case .search(let id):
                guard search else { return }
                let card = try workspace.library.card(id)
                workspace.navigate(.deck(card.deckID), fromRoot: true)
                workspace.sheet = .card(card)
            }
        } catch {
            workspace.message = Message(
                title: "Can’t Open This Item",
                body: "It may have been deleted or may still be syncing to this device.")
        }
    }
}

extension Workspace {
    fileprivate var canOpenStudyRequest: Bool {
        !isPresenting && removal == nil && message == nil && !importing && !syncing
    }
}

private struct StudyIntegrationModifier: ViewModifier {
    let workspace: Workspace
    @Environment(\.scenePhase) private var phase
    @AppStorage(StudyIntegration.handoffKey) private var handoff = true
    @AppStorage(StudyIntegration.searchKey) private var search = false
    private let requests = StudyRequests.shared

    func body(content: Content) -> some View {
        let userLibrary = StudyIntegration.isUserLibrary(workspace.library.url)
        let pendingID = phase == .active ? requests.readyID(in: workspace, handoff: handoff && userLibrary) : nil
        let reference = handoff && userLibrary ? StudyReference(workspace) : nil
        content
            .userActivity(StudyIntegration.handoffType, element: reference) { selection, activity in
                selection.write(to: activity)
            }
            .onContinueUserActivity(StudyIntegration.handoffType) { activity in
                if handoff, userLibrary, let ref = StudyReference(activity) { requests.open(.handoff(ref)) }
            }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard search, userLibrary,
                    let key = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                    key.hasPrefix(StudyIntegration.itemPrefix)
                else { return }
                let id = String(key.dropFirst(StudyIntegration.itemPrefix.count))
                if StudyIntegration.valid(id) { requests.open(.search(id)) }
            }
            .onChange(of: pendingID, initial: true) {
                if let id = pendingID {
                    requests.deliver(
                        id, to: workspace, handoff: handoff && userLibrary,
                        search: search && userLibrary)
                }
            }
            .onChange(of: search ? workspace.revision : nil, initial: true) {
                if userLibrary { SpotlightUpdates.shared.update(enabled: search, url: workspace.library.url) }
            }
    }
}

extension View {
    func studyIntegration(workspace: Workspace) -> some View {
        modifier(StudyIntegrationModifier(workspace: workspace))
    }
}

/// Serialize changes across the asynchronous system index boundary. Turning
/// indexing off waits for an outstanding batch and then erases the domain.
@MainActor @Observable
final class SpotlightUpdates {
    static let shared = SpotlightUpdates()
    private let index = PromptIndex()
    private var task: Task<Void, Never>?
    private(set) var issue: String?

    func update(enabled: Bool, url: URL) {
        let previous = task
        previous?.cancel()
        task = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            do {
                if enabled { try await Task.sleep(for: .milliseconds(250)) }
                try await index.synchronize(enabled: enabled, url: url)
                issue = nil
            } catch {
                if !Task.isCancelled {
                    issue =
                        enabled
                        ? "Spotlight couldn’t update the cards. Cardstock will retry."
                        : "Spotlight couldn’t remove the cards. Try again to clear the index."
                }
            }
        }
    }
}

private actor PromptIndex {
    private let populated = "cardstockSpotlightMayContainCards"
    private var revisions: [String: String]?

    func synchronize(enabled: Bool, url: URL) async throws {
        if !enabled, !UserDefaults.standard.bool(forKey: populated) { return }
        #if os(iOS)
            let index = CSSearchableIndex(name: StudyIntegration.domain, protectionClass: .complete)
        #else
            let index = CSSearchableIndex(name: StudyIntegration.domain)
        #endif
        // On a fresh launch, discard stale results left by changes made by
        // the MCP server while the app was closed. No second copy of the
        // user's library is kept in an app-managed cache.
        if !enabled || revisions == nil {
            try await index.deleteSearchableItems(withDomainIdentifiers: [StudyIntegration.domain])
            revisions = nil
            UserDefaults.standard.set(enabled, forKey: populated)
            guard enabled else { return }
            revisions = [:]
        }
        let source = try SpotlightSource(url: url)
        let current = try source.revisions()
        let removed = revisions?.keys.filter { current[$0] == nil } ?? []
        let changed = current.keys.filter { current[$0] != revisions?[$0] }
        for start in stride(from: 0, to: removed.count, by: 250) {
            try Task.checkCancellation()
            let ids = removed[start...].prefix(250)
            try await index.deleteSearchableItems(withIdentifiers: ids.map { StudyIntegration.itemPrefix + $0 })
            for id in ids { revisions?[id] = nil }
        }
        for start in stride(from: 0, to: changed.count, by: 250) {
            try Task.checkCancellation()
            let ids = Array(changed[start...].prefix(250))
            let rows = try source.prompts(for: ids)
            guard !rows.isEmpty else { continue }
            try await index.indexSearchableItems(rows.map(Self.item))
            for row in rows { revisions?[row.id] = current[row.id] }
        }
    }

    private static func item(_ row: SpotlightSource.Prompt) -> CSSearchableItem {
        let fields = CSSearchableItemAttributeSet(contentType: .plainText)
        fields.title = row.front.isEmpty ? "Media card" : String(row.front.prefix(180))
        fields.contentDescription = [row.deck, row.category].filter { !$0.isEmpty }.joined(separator: " · ")
        fields.textContent = row.front
        fields.keywords = [row.deck, row.category].filter { !$0.isEmpty } + row.tags
        let item = CSSearchableItem(
            uniqueIdentifier: StudyIntegration.itemPrefix + row.id,
            domainIdentifier: StudyIntegration.domain, attributeSet: fields)
        item.expirationDate = .distantFuture
        return item
    }
}
