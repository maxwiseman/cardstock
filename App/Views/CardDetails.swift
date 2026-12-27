import CardKit
import SwiftUI

/// Optional fields stay out of the way when creating a basic, two-sided card.
struct CardDetails: View {
    @Binding var card: Flashcard
    @FocusState private var focusedHint: Int?

    private var hints: [String] { card.hints ?? [] }

    var body: some View {
        DisclosureGroup("Hints & Source") {
            VStack(alignment: .leading, spacing: 12) {
                if !hints.isEmpty {
                    Text("Hints appear one at a time, in this order.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(hints.indices, id: \.self) { i in
                    HStack {
                        TextField("Hint \(i + 1)", text: hint(at: i), axis: .vertical)
                            .lineLimit(1...4).focused($focusedHint, equals: i)
                        Button("Remove Hint \(i + 1)", systemImage: "minus.circle") {
                            guard hints.indices.contains(i) else { return }
                            focusedHint = nil
                            card.hints?.remove(at: i)
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                        .help("Remove hint \(i + 1)")
                    }
                }
                if hints.count < 5 {
                    Button("Add Hint", systemImage: "plus") {
                        let index = hints.count
                        card.hints = hints + [""]
                        focusedHint = index
                    }
                    .buttonStyle(.borderless)
                }
                TextField(
                    "Source", text: Binding(get: { card.source ?? "" }, set: { card.source = $0 }),
                    prompt: Text("Source, page, slide or link"), axis: .vertical
                )
                .lineLimit(1...3)
                .autocorrectionDisabled()
            }
            .textFieldStyle(.roundedBorder)
            .padding(.vertical, 8)
        }
    }

    private func hint(at index: Int) -> Binding<String> {
        Binding(
            get: { hints.indices.contains(index) ? hints[index] : "" },
            set: { if hints.indices.contains(index) { card.hints?[index] = $0 } }
        )
    }
}
