import CardKit
import SwiftUI

struct SharedDraftInboxView: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var drafts = [SharedDraft]()
    @State private var unreadable = [UUID]()
    @State private var confirmCleanup = false
    @State private var path = [UUID]()
    @State private var issue: String?

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let issue {
                    ContentUnavailableView("Inbox Unavailable", systemImage: "tray", description: Text(issue))
                } else if drafts.isEmpty && unreadable.isEmpty {
                    ContentUnavailableView(
                        "No Shared Drafts", systemImage: "tray",
                        description: Text("Share text, a link or an image to Cardstock from another app."))
                } else {
                    List {
                        Section {
                            ForEach(drafts) { draft in
                                NavigationLink(value: draft.id) {
                                    HStack(spacing: 12) {
                                        Image(
                                            systemName: draft.hasImage
                                                ? "photo" : draft.source.isEmpty ? "text.quote" : "link"
                                        )
                                        .frame(width: 24).foregroundStyle(.secondary)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(draft.title).lineLimit(2)
                                            Text(draft.created, format: .dateTime.month().day().hour().minute())
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }.padding(.vertical, 5)
                                }
                            }
                        } footer: {
                            Text("Drafts stay on this device until you add them to a deck.")
                        }
                        if !unreadable.isEmpty {
                            Section {
                                Button("Discard Unreadable Drafts…", role: .destructive) { confirmCleanup = true }
                            } footer: {
                                Text(
                                    "Cardstock couldn’t open \(unreadable.count) shared \(unreadable.count == 1 ? "draft" : "drafts")."
                                )
                            }
                        }
                    }
                }
            }
            .navigationTitle("Shared Drafts")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .navigationDestination(for: UUID.self) { id in
                if let draft = drafts.first(where: { $0.id == id }) {
                    DraftReview(draft: draft) {
                        path.removeAll()
                        reload()
                        if drafts.isEmpty, unreadable.isEmpty, issue == nil { dismiss() }
                    }
                }
            }
        }
        .alert("Discard unreadable drafts?", isPresented: $confirmCleanup) {
            Button("Discard", role: .destructive) {
                do {
                    guard let inbox = SharedDraftInbox.current else { throw SharedDraftError.unavailable }
                    for id in unreadable { try inbox.discard(id) }
                    reload()
                } catch { issue = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only the drafts Cardstock couldn’t open will be removed. This action can’t be undone.")
        }
        .onAppear { reload() }
        .onChange(of: phase) { if phase == .active && path.isEmpty { reload() } }
        #if os(macOS)
            .frame(width: 545, height: 565)
        #endif
    }

    private func reload() {
        do {
            guard let inbox = SharedDraftInbox.current else { throw SharedDraftError.unavailable }
            (drafts, unreadable) = try inbox.drafts()
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}

private struct DraftReview: View {
    @Environment(Workspace.self) private var model
    @State var draft: SharedDraft
    let completed: () -> Void

    @State private var deckID = ""
    @State private var category = ""
    @State private var image: Data?
    @State private var onFront = true
    @State private var issue: String?
    @State private var confirmDeletion = false
    @State private var createDeck = false
    @State private var saved = false

    private var canAdd: Bool {
        guard !saved, model.summary(deckID) != nil, draft.validationIssue == nil,
            !draft.hasImage || image != nil
        else { return false }
        return (image != nil && onFront || !draft.front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && (image != nil && !onFront || !draft.back.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        Form {
            Section {
                if model.decks.isEmpty {
                    Button("Create a Deck…") { createDeck = true }
                } else {
                    Picker("Deck", selection: $deckID) {
                        if model.summary(deckID) == nil { Text("Choose a deck").tag("") }
                        ForEach(model.decks) { Text($0.deck.name).tag($0.id) }
                    }
                    CategoryField(deckID: deckID, name: $category)
                }
            }
            Section {
                if let image {
                    AttachmentView(image: image, audio: nil)
                    Picker("Image on", selection: $onFront) {
                        Text("Front").tag(true)
                        Text("Back").tag(false)
                    }.pickerStyle(.segmented)
                }
                TextField("Question", text: $draft.front, axis: .vertical).lineLimit(2...6)
                TextField("Answer", text: $draft.back, axis: .vertical).lineLimit(2...6)
                TextField("Source", text: $draft.source, axis: .vertical)
                    .lineLimit(1...3).autocorrectionDisabled()
            } footer: {
                if let issue = issue ?? draft.validationIssue {
                    Text(issue).foregroundStyle(.red)
                }
            }
            Section {
                Button("Discard Draft…", role: .destructive) { confirmDeletion = true }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Review Draft")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Add Card") { save() }.disabled(!canAdd)
            }
        }
        .alert("Discard this shared draft?", isPresented: $confirmDeletion) {
            Button("Discard", role: .destructive) { discard() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the draft from this device. Cards already in your library are unaffected.")
        }
        .sheet(isPresented: $createDeck, onDismiss: chooseDeck) { DeckEditor(deck: nil) }
        .onAppear {
            chooseDeck()
            do {
                guard let inbox = SharedDraftInbox.current else { throw SharedDraftError.unavailable }
                image = try inbox.image(for: draft)
            } catch { issue = error.localizedDescription }
        }
    }

    private func chooseDeck() {
        if model.summary(deckID) == nil { deckID = model.selected?.id ?? model.decks.first?.id ?? "" }
    }

    private func save() {
        guard canAdd else { return }
        do {
            guard let inbox = SharedDraftInbox.current else { throw SharedDraftError.unavailable }
            // Reopening an already imported draft after interrupted cleanup
            // must never overwrite an edited card or create a second copy.
            if (try? model.library.card(draft.id.uuidString)) == nil {
                var card = Flashcard(
                    id: draft.id.uuidString, deckID: deckID, front: draft.front,
                    back: draft.back, category: category)
                card.source = draft.source
                try model.library.commit(card, images: image.map { [onFront: $0] } ?? [:])
                model.refresh()
            }
            saved = true
            try inbox.discard(draft.id)
            completed()
        } catch {
            issue =
                saved
                ? "The card was added. You can discard this leftover draft safely."
                : error.localizedDescription
        }
    }

    private func discard() {
        do {
            guard let inbox = SharedDraftInbox.current else { throw SharedDraftError.unavailable }
            try inbox.discard(draft.id)
            completed()
        } catch { issue = error.localizedDescription }
    }
}
