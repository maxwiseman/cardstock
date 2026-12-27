import CardKit
import SwiftUI

struct CategoryField: View {
    @Environment(Workspace.self) private var model
    let deckID: String
    @Binding var name: String
    @State private var values = [String]()

    var body: some View {
        HStack {
            Image(systemName: "tag").foregroundStyle(.secondary)
            TextField("Category", text: $name, prompt: Text("Category, e.g. Key Dates"))
                .textFieldStyle(.roundedBorder)
            Menu {
                Button("Uncategorized") { name = "" }
                ForEach(values, id: \.self) { value in Button(value) { name = value } }
            } label: {
                Label("Choose Category", systemImage: "chevron.down.circle").labelStyle(.iconOnly)
            }
            .fixedSize()
        }
        .task(id: deckID) {
            values = (try? model.library.categories(in: deckID).filter { !$0.isEmpty }) ?? []
        }
    }
}

struct CategoryEditor: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    let deck: Deck
    let initial: Set<String>
    @State private var selected = Set<String>()
    @State private var name = ""
    @State private var search = ""
    @State private var issue: String?
    @State private var rows = [StudyItem]()
    @State private var more = false

    var body: some View {
        EditorFrame(title: "Categorize Cards", action: "Apply", disabled: selected.isEmpty, save: apply) {
            VStack(alignment: .leading, spacing: 12) {
                CategoryField(deckID: deck.id, name: $name)
                Text("Choose an existing category or type a new one. Leave it blank to remove the category.")
                    .font(.caption).foregroundStyle(.secondary)
                if let issue { Text(issue).foregroundStyle(.red) }
                TextField("Find cards by text or tag", text: $search).textFieldStyle(.roundedBorder)
                HStack {
                    Text("\(selected.count) selected").foregroundStyle(.secondary)
                    Spacer()
                    Button("Select Shown") { selected.formUnion(rows.map(\.id)) }
                    Button("Clear") { selected.removeAll() }.disabled(selected.isEmpty)
                }.font(.callout)
                List {
                    ForEach(rows) { item in
                        Button {
                            if !selected.insert(item.id).inserted { selected.remove(item.id) }
                        } label: {
                            HStack {
                                Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(item.id) ? Color.accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    MathText(item.card.questionPreview, compact: true)
                                        .lineLimit(1)
                                    Text(item.card.category ?? "Uncategorized").font(.caption).foregroundStyle(
                                        .secondary)
                                }
                                Spacer()
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected.contains(item.id) ? .isSelected : [])
                    }
                    if more { Button("Show More") { load(reset: false) } }
                }.listStyle(.plain)
            }
            .padding(20)
        }
        .onAppear { selected = initial }
        .task(id: search) {
            if !search.isEmpty { do { try await Task.sleep(for: .milliseconds(160)) } catch { return } }
            load(reset: true)
        }
        #if os(macOS)
            .frame(width: 520, height: 590)
        #endif
    }

    func load(reset: Bool) {
        do {
            let page = try model.library.items(
                deckID: deck.id, search: search, limit: 101, offset: reset ? 0 : rows.count)
            if reset { rows.removeAll() }
            rows.append(contentsOf: page.prefix(100))
            more = page.count > 100
        } catch { issue = error.localizedDescription }
    }

    func apply() {
        do {
            try model.library.categorize(Array(selected), in: deck.id, as: name)
            model.refresh()
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
