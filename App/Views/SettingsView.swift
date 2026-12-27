import CardKit
import SwiftUI

struct SettingsView: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false
    @State private var voiceTab = false
    #if os(iOS)
        @AppStorage("answerHaptics") private var haptics = true
    #endif

    var body: some View {
        Group {
            #if os(macOS)
                VStack(spacing: 0) {
                    HStack {
                        Spacer().frame(width: 65)
                        Spacer(minLength: 0)
                        Picker("Settings", selection: $voiceTab) {
                            Text("General").tag(false)
                            Text("Pronunciation").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 240)
                        Spacer(minLength: 0)
                        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                    }.padding(20)
                    Form {
                        if voiceTab { VoiceSettings() } else { general }
                    }.formStyle(.grouped).id(voiceTab)
                }
            #else
                NavigationStack {
                    Form {
                        Section {
                            NavigationLink {
                                Form { VoiceSettings() }.navigationTitle("Pronunciation")
                            } label: {
                                Label("Pronunciation", systemImage: "speaker.wave.2")
                            }
                            if UIDevice.current.userInterfaceIdiom == .phone {
                                Toggle(isOn: $haptics) {
                                    Label("Answer Haptics", systemImage: "iphone.radiowaves.left.and.right")
                                }
                            }
                        }
                        general
                    }
                    .navigationTitle("Settings")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { dismiss() }
                        }
                    }
                }
            #endif
        }
        .alert("Remove all example decks?", isPresented: $confirm) {
            Button("Remove", role: .destructive) {
                model.remove(.samples)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This also deletes cards you added to the example decks.")
        }
        #if os(macOS)
            .frame(width: 520, height: 565)
        #endif
    }

    @ViewBuilder private var general: some View {
        Section("Library") {
            LabeledContent("All decks", value: "\(model.decks.count)")
            LabeledContent("Cards", value: "\(model.count)")
            if model.hasSamples {
                Button("Remove Example Decks…", role: .destructive) { confirm = true }
            }
        }
        IntegrationSettings()
        Section("iCloud") {
            if model.cloud != nil {
                if let issue = model.syncIssue { Text(issue).foregroundStyle(.secondary) }
                if let date = model.lastSync { Text("Last synced \(date.formatted())") }
                if let date = model.retryAt {
                    Text("Retrying \(date.formatted(.relative(presentation: .numeric)))")
                } else {
                    Button(model.syncing ? "Syncing…" : "Sync Now") { Task { await model.sync() } }
                        .disabled(model.syncing)
                }
            } else {
                Label("On this device", systemImage: "internaldrive")
                Text(
                    "This build stores cards and progress locally. iCloud sync requires a build signed with the Cardstock CloudKit container."
                )
                .foregroundStyle(.secondary)
            }
        }
        #if os(macOS)
            Section("Agent access") {
                Text(
                    "The local cardstock-mcp server shares this Mac library. Mark a deck as a question bank to make it easier to discover."
                )
                Button("Show Library in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([model.library.url])
                }
            }
        #endif
    }
}
