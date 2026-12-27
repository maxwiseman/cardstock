import CardKit
import SwiftUI
import UniformTypeIdentifiers

struct ExportDeckView: View {
    let deck: Deck
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var format = DeckExportFormat.package
    @State private var preparing = false
    @State private var presenting = false
    @State private var prepared: PreparedDeck?
    @State private var issue: String?

    var body: some View {
        EditorFrame(
            title: "Export Deck", action: "Export…", disabled: preparing || presenting,
            save: { preparing = true }
        ) {
            Form {
                Section {
                    Text(deck.name).font(.headline)
                    Picker("Format", selection: $format) {
                        Text("Anki Package (.apkg)").tag(DeckExportFormat.package)
                        Text("Tab-Separated Text (.txt)").tag(DeckExportFormat.text)
                    }
                    .disabled(preparing)
                } footer: {
                    Text(
                        format == .package
                            ? "Includes cards, tags, categories, images and audio. Diagrams become pairs of images with the label hidden and revealed."
                            : "Includes front and back text, tags and categories. Choose Anki Package to keep images, diagrams and audio."
                    )
                }
                Section {
                    if preparing {
                        ProgressView("Preparing deck…").controlSize(.small)
                    } else if let issue {
                        Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                } footer: {
                    Text("Formulas use the saved example. Study history, notes and review dates stay in Cardstock.")
                }
            }
            .formStyle(.grouped)
        }
        #if os(macOS)
            .frame(width: 470, height: 320)
        #else
            .presentationDetents([.medium, .large])
        #endif
        .task(id: preparing) {
            guard preparing else { return }
            issue = nil
            defer { preparing = false }
            do {
                let item = try await PreparedDeck.build(deck, in: model.library.url, format: format)
                try Task.checkCancellation()
                prepared = item
                presenting = true
            } catch is CancellationError {
            } catch { issue = error.localizedDescription }
        }
        .fileExporter(
            isPresented: $presenting, document: prepared, contentTypes: [format.contentType],
            defaultFilename: prepared?.url.deletingPathExtension().lastPathComponent
        ) { result in
            prepared = nil
            switch result {
            case .success: dismiss()
            case .failure(let error): issue = error.localizedDescription
            }
        } onCancellation: {
            prepared = nil
        }
    }
}

private nonisolated enum DeckExportFormat: Sendable {
    case package, text
    var contentType: UTType {
        switch self {
        case .package: UTType(importedAs: "net.ankiweb.apkg", conformingTo: .archive)
        case .text: .plainText
        }
    }
}

/// Keep the staged file alive until the system finishes saving or the user cancels.
/// Large packages travel as files, without materializing their bytes in the UI.
private nonisolated final class PreparedDeck: FileDocument {
    let url: URL
    private init(url: URL) { self.url = url }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    @concurrent static func build(_ deck: Deck, in database: URL, format: DeckExportFormat) async throws -> PreparedDeck
    {
        let library = try Library(url: database)
        let folder = URL.temporaryDirectory.appending(path: "CardstockExport-\(UUID())", directoryHint: .isDirectory)
        let badCharacters = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        let stripped = deck.name.components(separatedBy: badCharacters).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var name = ""
        for character in stripped {
            guard name.utf8.count + character.utf8.count <= 180 else { break }
            name.append(character)
        }
        let url = folder.appending(component: name.isEmpty ? "Cards" : name)
            .appendingPathExtension(format == .package ? "apkg" : "txt")
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let output = PreparedDeck(url: url)
        switch format {
        case .package: try library.exportAnki(deck.id, to: url)
        case .text: try library.exportText(deckID: deck.id, to: url)
        }
        return output
    }

    static var readableContentTypes: [UTType] { [] }
    static var writableContentTypes: [UTType] { [DeckExportFormat.package.contentType, .plainText] }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let wrapper = try FileWrapper(url: url, options: [])
        wrapper.preferredFilename = url.lastPathComponent
        return wrapper
    }
}
