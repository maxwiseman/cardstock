import SwiftUI

struct IntegrationSettings: View {
    @Environment(Workspace.self) private var workspace
    @AppStorage(StudyIntegration.handoffKey) private var handoff = true
    @AppStorage(StudyIntegration.searchKey) private var search = false
    #if os(macOS)
        @AppStorage(StudyIntegration.mcpKey) private var mcp = false
    #endif
    private let updates = SpotlightUpdates.shared

    var body: some View {
        if StudyIntegration.isUserLibrary(workspace.library.url) {
            #if os(macOS)
                Section {
                    Toggle("Allow Local MCP Access", isOn: $mcp)
                } footer: {
                    Text(
                        "Allows local programs to read and edit all decks and progress through Cardstock’s MCP server. Turn off to block new requests."
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
            #endif
            Section {
                Toggle("Continue with Handoff", isOn: $handoff)
                Toggle("Show Cards in Spotlight", isOn: $search)
                if let issue = updates.issue {
                    Text(issue).foregroundStyle(.secondary)
                    Button("Try Again") { updates.update(enabled: search, url: workspace.library.url) }
                }
            } header: {
                Text("System")
            } footer: {
                Text(
                    "Handoff shares the current deck and card IDs. Spotlight searches card fronts, deck names, categories and tags on this device."
                )
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
