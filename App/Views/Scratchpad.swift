#if os(iOS)
    import PencilKit
    import SwiftUI

    /// Keep pencil work in memory for the active question only.
    struct Scratchpad: View {
        @Environment(\.dismiss) private var dismiss
        let prompt: String
        @Binding var drawing: PKDrawing
        @State private var canvas = PKCanvasView()
        @State private var erasing = false

        var body: some View {
            NavigationStack {
                VStack(spacing: 0) {
                    ScrollView {
                        MathText(prompt, size: 20, inlineSize: 17).frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }.frame(maxHeight: 130)
                    Divider()
                    DrawingSurface(canvas: canvas, initial: drawing, erasing: erasing)
                    Divider()
                    HStack(spacing: 26) {
                        Button("Undo", systemImage: "arrow.uturn.backward") { canvas.undoManager?.undo() }
                        Button("Redo", systemImage: "arrow.uturn.forward") { canvas.undoManager?.redo() }
                        Spacer()
                        Button(erasing ? "Draw" : "Erase", systemImage: erasing ? "pencil" : "eraser") {
                            erasing.toggle()
                        }
                        Button("Clear", systemImage: "trash") { canvas.drawing = PKDrawing() }
                    }
                    .labelStyle(.iconOnly).font(.title3).padding()
                    Text("Scratch work clears when you move to the next card.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal).padding(.bottom, 10)
                }
                .navigationTitle("Scratchpad")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }.onDisappear { drawing = canvas.drawing }
        }
    }

    private struct DrawingSurface: UIViewRepresentable {
        let canvas: PKCanvasView
        let initial: PKDrawing
        let erasing: Bool
        func makeUIView(context: Context) -> PKCanvasView {
            canvas.drawing = initial
            canvas.drawingPolicy = .anyInput
            canvas.backgroundColor = .systemBackground
            canvas.isScrollEnabled = false
            return canvas
        }
        func updateUIView(_ view: PKCanvasView, context: Context) {
            if erasing {
                view.tool = PKEraserTool(.vector)
            } else {
                view.tool = PKInkingTool(.pen, color: .label, width: 3)
            }
        }
    }
#endif
