import SwiftUI

#if os(macOS)
    import AppKit

    final class ShareViewController: NSViewController {
        override func loadView() {
            view = NSHostingView(rootView: ShareComposition { [weak self] in self?.extensionContext })
            preferredContentSize = NSSize(width: 480, height: 410)
        }
    }
#else
    import UIKit

    final class ShareViewController: UIViewController {
        override func viewDidLoad() {
            super.viewDidLoad()
            let host = UIHostingController(rootView: ShareComposition { [weak self] in self?.extensionContext })
            addChild(host)
            host.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(host.view)
            NSLayoutConstraint.activate([
                host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                host.view.topAnchor.constraint(equalTo: view.topAnchor),
                host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            host.didMove(toParent: self)
        }
    }
#endif

private struct ShareComposition: View {
    let context: () -> NSExtensionContext?
    @State private var draft = SharedDraft()
    @State private var includesLink = false
    @State private var image: Data?
    @State private var ready = false
    @State private var completed = false
    @State private var issue: String?

    var body: some View {
        #if os(macOS)
            VStack(spacing: 0) {
                Text("Share to Cardstock").font(.headline).padding(.vertical, 16)
                Divider()
                content
                Divider()
                HStack {
                    Spacer()
                    cancelButton
                    saveButton
                }.padding(14)
            }
            .frame(minWidth: 360, minHeight: 300)
        #else
            NavigationStack {
                content
                    .navigationTitle("Share to Cardstock")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { cancelButton.labelStyle(.iconOnly) }
                        ToolbarItem(placement: .confirmationAction) { saveButton }
                    }
            }
        #endif
    }

    private var content: some View {
        Group {
            if ready {
                Form {
                    Section {
                        if let image {
                            imagePreview(image)
                        }
                        TextField("Question", text: $draft.front, axis: .vertical).lineLimit(1...5)
                        TextField("Answer", text: $draft.back, axis: .vertical).lineLimit(1...5)
                        if includesLink {
                            TextField("Source", text: $draft.source, axis: .vertical)
                                .lineLimit(1...2)
                                .autocorrectionDisabled()
                        }
                    } footer: {
                        if let problem = draft.validationIssue ?? issue {
                            Text(problem).foregroundStyle(.red)
                        } else {
                            Text("You can finish either side later. Open Shared Drafts in Cardstock to choose a deck.")
                        }
                    }
                }.formStyle(.grouped)
            } else if let issue {
                ContentUnavailableView("Can’t Share", systemImage: "tray", description: Text(issue))
            } else {
                ProgressView("Preparing Draft…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            guard !ready, issue == nil else { return }
            do {
                guard SharedDraftInbox.current != nil else { throw SharedDraftError.unavailable }
                guard let items = context()?.inputItems as? [NSExtensionItem] else {
                    throw SharedDraftError.unsupported
                }
                let shared = try await ShareInput.load(from: items)
                guard !Task.isCancelled else { return }
                draft = shared.draft
                includesLink = !shared.draft.source.isEmpty
                image = shared.image
                ready = true
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    @ViewBuilder private func imagePreview(_ data: Data) -> some View {
        #if os(macOS)
            if let value = NSImage(data: data) {
                Image(nsImage: value).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 140)
            }
        #else
            if let value = UIImage(data: data) {
                Image(uiImage: value).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 180)
            }
        #endif
    }

    private var cancelButton: some View {
        Button("Cancel", systemImage: "xmark", role: .cancel) {
            context()?.cancelRequest(withError: CocoaError(.userCancelled))
        }.keyboardShortcut(.cancelAction)
    }

    private var saveButton: some View {
        Button("Save Draft") {
            do {
                guard let context = context(), let inbox = SharedDraftInbox.current else {
                    throw SharedDraftError.unavailable
                }
                try inbox.enqueue(draft, image: image)
                completed = true
                context.completeRequest(returningItems: nil)
            } catch {
                issue = error.localizedDescription
            }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!ready || completed || draft.validationIssue != nil)
    }
}
