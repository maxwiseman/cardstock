import CardKit
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

extension Flashcard {
    nonisolated var questionPreview: String {
        if !front.isEmpty { return front }
        if frontImage != nil { return "Image question" }
        if frontAudio != nil { return "Audio question" }
        return "Media card"
    }

    /// Distinguish neighboring image-only masks when a deck has repeated prompts.
    nonisolated var answerPreview: String {
        if !back.isEmpty { return back }
        guard let mask = occlusion else {
            if backImage != nil { return "Image answer" }
            if backAudio != nil { return "Audio answer" }
            return "Media answer"
        }
        let column = min(2, Int(3 * (mask.x + mask.width / 2)))
        let row = min(2, Int(3 * (mask.y + mask.height / 2)))
        let position = [
            "upper left", "top", "upper right", "left", "center", "right", "lower left", "bottom", "lower right",
        ][3 * row + column]
        return "Diagram · \(position)"
    }
}

/// The overlay uses the fitted image's own bounds. Any surrounding letterbox
/// or attachment padding is intentionally outside its coordinate space.
struct MaskedPicture: View {
    let data: Data
    let mask: OcclusionMask?
    let revealed: Bool
    var maximumHeight: CGFloat = 320
    var availableWidth: CGFloat? = nil
    var expandRequest = 0
    @State private var picture: DiagramImage?
    @State private var failed = false
    @State private var enlarged = false
    private var enlargeLabel: String { mask == nil ? "Enlarge Image" : "Enlarge Diagram" }

    var body: some View {
        Group {
            if let picture, picture.data == data {
                let fitted = availableWidth.map { $0 * CGFloat(picture.pixels.height) / CGFloat(picture.pixels.width) }
                DiagramFace(pixels: picture.pixels, mask: mask, revealed: revealed)
                    .frame(maxWidth: .infinity, maxHeight: min(maximumHeight, fitted ?? maximumHeight))
                    .onChange(of: expandRequest) { enlarged = true }
                    .contextMenu {
                        Button(enlargeLabel, systemImage: "arrow.up.left.and.arrow.down.right") { enlarged = true }
                    }
                    .accessibilityAction(named: Text(enlargeLabel)) { enlarged = true }
                    .sheet(isPresented: $enlarged) {
                        EnlargedDiagram(pixels: picture.pixels, mask: mask, revealed: revealed)
                    }
            } else if failed {
                Label(
                    mask == nil ? "Image unavailable" : "Diagram unavailable",
                    systemImage: "photo.badge.exclamationmark")
            } else {
                ProgressView().frame(height: 120)
            }
        }
        .task(id: data) {
            guard picture?.data != data else { return }
            failed = false
            let bytes = data
            let decoded = await Task.detached { try? DiagramImage(data: bytes) }.value
            guard !Task.isCancelled else { return }
            picture = decoded
            failed = decoded == nil
        }
    }
}

private struct DiagramFace: View {
    let pixels: CGImage
    let mask: OcclusionMask?
    let revealed: Bool

    var body: some View {
        Image(decorative: pixels, scale: 1)
            .resizable().scaledToFit()
            .background(.white)
            .overlay {
                if let mask {
                    GeometryReader { geometry in
                        let box = mask.rect(in: geometry.size)
                        let diameter = min(box.width, box.height)
                        Rectangle()
                            .fill(revealed ? Color.clear : Color.indigo)
                            .overlay {
                                if revealed {
                                    Rectangle().strokeBorder(.green, lineWidth: 2)
                                } else if diameter > 12 {
                                    Image(systemName: "questionmark").font(
                                        .system(size: min(18, diameter * 0.6), weight: .bold)
                                    )
                                    .foregroundStyle(.white)
                                }
                            }
                            .frame(width: box.width + 2, height: box.height + 2)
                            .position(x: box.midX, y: box.midY)
                    }
                }
            }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                mask == nil
                    ? "Card image"
                    : (revealed ? "Diagram with the answer highlighted" : "Diagram with one hidden label"))
    }
}

private struct EnlargedDiagram: View {
    @Environment(\.dismiss) private var dismiss
    let pixels: CGImage
    let mask: OcclusionMask?
    let revealed: Bool
    @State private var zoom = 1.0

    var body: some View {
        VStack {
            HStack {
                Label("Zoom", systemImage: "magnifyingglass").labelStyle(.iconOnly)
                Slider(value: $zoom, in: 1...5).accessibilityLabel("Zoom")
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            GeometryReader { geometry in
                ScrollView([.horizontal, .vertical]) {
                    DiagramFace(pixels: pixels, mask: mask, revealed: revealed)
                        .frame(width: geometry.size.width * zoom, height: geometry.size.height * zoom)
                }
            }
        }
        .padding()
        #if os(macOS)
            .frame(width: 780, height: 580)
        #endif
    }
}

struct DiagramEditor: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    let deck: Deck
    let existing: Flashcard?
    private let initialCategory: String
    @State private var category: String
    @State private var prompt: String
    @State private var picture: DiagramImage?
    @State private var labels: [DiagramLabel] = []
    @State private var selected = 0
    @State private var undo: [([DiagramLabel], Int)] = []
    @State private var selectingFile = false
    @State private var photo: PhotosPickerItem?
    @State private var loading = false
    @State private var preview = false
    @State private var history = false
    @State private var details = false
    @State private var issue: String?
    @FocusState private var typing: Bool

    init(deck: Deck, existing: Flashcard?, category: String?) {
        self.deck = deck
        self.existing = existing
        initialCategory = existing?.category ?? category ?? ""
        _category = State(initialValue: initialCategory)
        _prompt = State(initialValue: existing?.front ?? "Name the hidden label.")
        if let existing, let mask = existing.occlusion {
            _labels = State(initialValue: [DiagramLabel(mask: mask, answer: existing.back)])
        }
    }

    private var valid: Bool {
        picture != nil && !labels.isEmpty && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasChanges: Bool {
        if category != initialCategory || prompt != (existing?.front ?? "Name the hidden label.") { return true }
        guard let existing else { return !labels.isEmpty }
        return labels.first?.mask != existing.occlusion || labels.first?.answer != existing.back
    }

    var body: some View {
        EditorFrame(
            title: existing == nil ? "Image Occlusion" : "Edit Diagram",
            action: existing == nil ? "Create" : "Save", disabled: !valid, hasChanges: hasChanges, save: save
        ) {
            VStack(alignment: .leading, spacing: 14) {
                if let picture {
                    editor(picture)
                } else if loading {
                    ProgressView("Opening image…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if existing != nil {
                    ContentUnavailableView(
                        "Image unavailable", systemImage: "photo",
                        description: Text("Try again when this diagram has synced to your library."))
                } else {
                    chooser
                }
            }
            .padding(20)
        }
        #if os(macOS)
            .frame(width: 740, height: 655)
        #endif
        .fileImporter(isPresented: $selectingFile, allowedContentTypes: [.image]) { value in
            guard case .success(let url) = value else {
                if case .failure(let error) = value { issue = error.localizedDescription }
                return
            }
            load {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= DiagramImage.byteLimit else {
                    throw LibraryError("Choose an image under 20 MB.")
                }
                return try Data(contentsOf: url)
            }
        }
        .onChange(of: photo) {
            guard let photo else { return }
            load {
                guard let bytes = try await photo.loadTransferable(type: Data.self) else {
                    throw LibraryError("This photo couldn’t be loaded. Try another one.")
                }
                return bytes
            }
        }
        .onChange(of: model.revision, initial: true) {
            guard let id = existing?.frontImage, picture == nil, !loading,
                let bytes = try? model.library.media(id)
            else { return }
            load { bytes }
        }
        .alert("Diagram", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") {}
        } message: {
            Text(issue ?? "")
        }
        .sheet(isPresented: $history) { if let existing { CardHistoryView(card: existing) } }
    }

    private var chooser: some View {
        VStack(spacing: 16) {
            Image(systemName: "rectangle.dashed")
                .font(.system(size: 44, weight: .medium)).foregroundStyle(.indigo)
            Text("Choose a diagram").font(.title2.bold())
            Text("Draw over the labels you want to remember. Each hidden label becomes a separate card.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 330)
            HStack {
                Button("Files", systemImage: "folder") { selectingFile = true }
                PhotosPicker(selection: $photo, matching: .images) {
                    Label("Photos", systemImage: "photo")
                }
            }.buttonStyle(.bordered).controlSize(.large)
            Button("Try Example Diagram") { example() }.buttonStyle(.borderless)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func editor(_ picture: DiagramImage) -> some View {
        HStack(spacing: 13) {
            Text(heading).font(.headline).lineLimit(1)
            Spacer()
            if existing != nil {
                Button("Card History", systemImage: "clock.arrow.circlepath") { history = true }
                    .help("Card History")
            }
            if existing == nil {
                if labels.isEmpty {
                    Button("Change Image", systemImage: "photo") {
                        self.picture = nil
                        undo.removeAll()
                        selected = 0
                    }.help("Change Image")
                }
                Button("Add Mask", systemImage: "plus.rectangle.on.rectangle") { addMask() }
                    .disabled(labels.count == DiagramLabel.limit || preview)
                    .help("Add a mask without drawing")
            }
            Button("Undo", systemImage: "arrow.uturn.backward") { undoEdit() }
                .disabled(undo.isEmpty).help("Undo the last mask edit")
            Button(preview ? "Edit" : "Preview", systemImage: preview ? "pencil" : "eye") {
                typing = false
                preview.toggle()
            }.disabled(labels.isEmpty).help("Preview the current card")
        }.buttonStyle(.borderless).labelStyle(.iconOnly)
        Group {
            if preview, labels.indices.contains(selected) {
                DiagramFace(pixels: picture.pixels, mask: labels[selected].mask, revealed: false)
            } else {
                MaskCanvas(pixels: picture.pixels, labels: labels, selected: $selected, commit: apply)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 10))
        if showInstructions {
            Text(instructions).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if !preview, labels.indices.contains(selected) {
            answerField
        }
        DisclosureGroup("Card Details", isExpanded: $details) {
            VStack(spacing: 10) {
                TextField("Question", text: $prompt).textFieldStyle(.roundedBorder)
                CategoryField(deckID: deck.id, name: $category)
            }.padding(.top, 10)
        }
    }

    private var showInstructions: Bool {
        #if os(macOS)
            true
        #else
            !typing
        #endif
    }

    private var heading: String {
        if preview { return "Preview" }
        if existing != nil { return deck.name }
        if labels.isEmpty { return "Draw a mask" }
        return "\(labels.count) \(labels.count == 1 ? "card" : "cards")"
    }

    private var instructions: String {
        if preview { return prompt }
        if labels.isEmpty { return "Draw over a label. Add its name for written answers and quizzes." }
        if existing != nil { return "Drag the mask to move it, pull its corner to resize, or draw a replacement." }
        if labels.count >= DiagramLabel.limit { return "This diagram has the maximum of \(DiagramLabel.limit) masks." }
        return "Draw another mask, drag to move, or pull a corner to resize. Labels enable automatic grading."
    }

    private var answerField: some View {
        HStack {
            if labels.count > 1 {
                Menu {
                    ForEach(labels.indices, id: \.self) { index in
                        Button {
                            selected = index
                        } label: {
                            let name = labels[index].answer.isEmpty ? "Image only" : labels[index].answer
                            if index == selected {
                                Label("\(index+1). \(name)", systemImage: "checkmark")
                            } else {
                                Text("\(index+1). \(name)")
                            }
                        }
                    }
                } label: {
                    Text("\(selected + 1) of \(labels.count)").monospacedDigit()
                }
                .fixedSize().accessibilityLabel("Select label").accessibilityValue("\(selected+1) of \(labels.count)")
            }
            // A field can deliver its last edit while a mask is being removed.
            // Bind to the stable ID so a late edit never lands on its neighbor.
            let id = labels[selected].id
            TextField(
                "Answer for mask \(selected + 1) (optional)",
                text: Binding(
                    get: {
                        labels.first(where: { $0.id == id })?.answer ?? ""
                    },
                    set: { value in
                        guard let index = labels.firstIndex(where: { $0.id == id }) else { return }
                        labels[index].answer = value
                    })
            )
            .textFieldStyle(.roundedBorder).focused($typing)
            .submitLabel(.done).onSubmit { typing = false }
            .accessibilityLabel("Optional answer for mask \(selected + 1)")
            if existing == nil {
                Button("Remove Mask", systemImage: "trash", role: .destructive) {
                    checkpoint()
                    labels.remove(at: selected)
                    selected = max(0, min(labels.count - 1, selected))
                }.buttonStyle(.borderless).labelStyle(.iconOnly).help("Remove this mask")
            }
        }
    }

    private func load(_ read: @escaping @Sendable () async throws -> Data) {
        loading = true
        Task {
            defer {
                loading = false
                photo = nil
            }
            do {
                picture = try await Task.detached(priority: .userInitiated) {
                    try await DiagramImage(data: read())
                }.value
            } catch { issue = error.localizedDescription }
        }
    }

    private func checkpoint() {
        if undo.count == 30 { undo.removeFirst() }
        undo.append((labels, selected))
    }

    private func undoEdit() {
        guard let state = undo.popLast() else { return }
        preview = false
        var previous = state.0
        for index in previous.indices {
            if let answer = labels.first(where: { $0.id == previous[index].id })?.answer {
                previous[index].answer = answer
            }
        }
        labels = previous
        selected = state.1
    }

    private func addMask() {
        let y = Double(labels.count % 6) * 0.13 + 0.1
        let x = Double(labels.count / 6) * 0.2 + 0.05
        if let mask = OcclusionMask(x: x, y: y, width: 0.28, height: 0.1) { apply(nil, mask) }
    }

    private func apply(_ index: Int?, _ mask: OcclusionMask) {
        if let index = index ?? (existing == nil ? nil : 0), labels.indices.contains(index) {
            selected = index
            guard labels[index].mask != mask else { return }
            checkpoint()
            labels[index].mask = mask
        } else if labels.count < DiagramLabel.limit {
            checkpoint()
            labels.append(DiagramLabel(mask: mask))
            selected = labels.count - 1
            typing = false
        }
    }

    private func example() {
        do {
            picture = try ExampleTriangle.picture()
            prompt = "Which part of the triangle is hidden?"
            labels = ExampleTriangle.labels
        } catch { issue = error.localizedDescription }
    }

    private func save() {
        guard let picture else { return }
        do {
            if let existing, let label = labels.first {
                try model.library.updateDiagram(existing, label: label, prompt: prompt, category: category)
            } else {
                try model.library.createDiagram(
                    in: deck.id, image: picture, labels: labels,
                    prompt: prompt, category: category)
            }
            model.refresh()
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

private struct DiagramDrag {
    let startLocation: CGPoint
    let location: CGPoint
    var translation: CGSize {
        CGSize(width: location.x - startLocation.x, height: location.y - startLocation.y)
    }
}

#if os(macOS)
    /// Track the mouse on the fitted image, including a drag that ends
    /// outside it. Mask storage, undo and rendering belong to SwiftUI.
    private struct DiagramPointer: NSViewRepresentable {
        let moved: (DiagramDrag) -> Void
        let ended: (DiagramDrag) -> Void

        func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }

        func updateNSView(_ surface: Surface, context: Context) {
            surface.moved = moved
            surface.ended = ended
        }

        final class Surface: NSView {
            private var start: CGPoint?
            var moved: ((DiagramDrag) -> Void)?
            var ended: ((DiagramDrag) -> Void)?

            override var isFlipped: Bool { true }
            override var mouseDownCanMoveWindow: Bool { false }
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

            override func resetCursorRects() {
                super.resetCursorRects()
                addCursorRect(bounds, cursor: .crosshair)
            }

            override func mouseDown(with event: NSEvent) {
                start = convert(event.locationInWindow, from: nil)
            }

            override func mouseDragged(with event: NSEvent) {
                guard let start else { return }
                moved?(DiagramDrag(startLocation: start, location: convert(event.locationInWindow, from: nil)))
            }

            override func mouseUp(with event: NSEvent) {
                guard let start else { return }
                self.start = nil
                ended?(DiagramDrag(startLocation: start, location: convert(event.locationInWindow, from: nil)))
            }
        }
    }
#endif

private struct MaskCanvas: View {
    let pixels: CGImage
    let labels: [DiagramLabel]
    @Binding var selected: Int
    let commit: (Int?, OcclusionMask) -> Void
    #if os(macOS)
        @State private var drag: DiagramDrag?
    #else
        @GestureState private var drag: DiagramDrag?
    #endif

    var body: some View {
        Image(decorative: pixels, scale: 1)
            .resizable().scaledToFit().background(.white)
            .overlay {
                GeometryReader { geometry in
                    let size = geometry.size
                    let candidate = drag.flatMap { change($0, size) }
                    ZStack(alignment: .topLeading) {
                        ForEach(labels.indices, id: \.self) { i in
                            let mask = candidate?.index == i ? (candidate?.mask ?? labels[i].mask) : labels[i].mask
                            outline(mask.rect(in: size), index: i, active: i == (candidate?.index ?? selected))
                        }
                        if let candidate, candidate.index == nil {
                            outline(candidate.mask.rect(in: size), index: labels.count, active: true)
                        }
                    }
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .clipped().contentShape(Rectangle())
                    #if os(macOS)
                        .overlay {
                            DiagramPointer {
                                drag = $0
                            } ended: { value in
                                drag = nil
                                if let change = change(value, size) {
                                    commit(change.index, change.mask)
                                }
                            }
                        }
                    #else
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .updating($drag) { value, state, _ in
                                    state = DiagramDrag(startLocation: value.startLocation, location: value.location)
                                }
                                .onEnded { value in
                                    let final = DiagramDrag(
                                        startLocation: value.startLocation, location: value.location)
                                    if let change = change(final, size) {
                                        commit(change.index, change.mask)
                                    }
                                })
                    #endif
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Diagram")
            .accessibilityHint("Adjust the selected area using actions.")
            .accessibilityActions {
                if labels.indices.contains(selected) {
                    Button("Move left") { adjust(x: -0.02) }
                    Button("Move right") { adjust(x: 0.02) }
                    Button("Move up") { adjust(y: -0.02) }
                    Button("Move down") { adjust(y: 0.02) }
                    Button("Wider") { adjust(width: 0.02) }
                    Button("Narrower") { adjust(width: -0.02) }
                    Button("Taller") { adjust(height: 0.02) }
                    Button("Shorter") { adjust(height: -0.02) }
                }
            }
    }

    private func adjust(x: Double = 0, y: Double = 0, width: Double = 0, height: Double = 0) {
        guard labels.indices.contains(selected) else { return }
        let mask = labels[selected].mask.moved(by: CGSize(width: x, height: y), in: CGSize(width: 1, height: 1))
        if let result = OcclusionMask(
            x: mask.x, y: mask.y,
            width: min(1 - mask.x, max(0.01, mask.width + width)),
            height: min(1 - mask.y, max(0.01, mask.height + height)))
        {
            commit(selected, result)
        }
    }

    private func outline(_ rect: CGRect, index: Int, active: Bool) -> some View {
        let color: Color = active ? .indigo : .gray
        return Rectangle()
            .fill(color.opacity(active ? 0.16 : 0.10))
            .overlay {
                Rectangle().strokeBorder(
                    color, style: StrokeStyle(lineWidth: active ? 2.5 : 1.5, dash: active ? [] : [5, 3]))
            }
            .frame(width: rect.width, height: rect.height)
            .overlay(alignment: .topLeading) {
                Text("\(index+1)").font(.caption2.bold()).monospacedDigit()
                    .frame(minWidth: 17, minHeight: 17)
                    .foregroundStyle(.white).background(color, in: .circle)
                    .offset(x: rect.minX > 8 ? -8 : 0, y: rect.minY > 17 ? -15 : 0)
            }
            .overlay(alignment: .bottomTrailing) {
                if active {
                    Circle().fill(.indigo).frame(width: 13, height: 13)
                        .overlay(Circle().stroke(.white, lineWidth: 1.5)).offset(x: 5, y: 5)
                }
            }
            .position(x: rect.midX, y: rect.midY)
    }

    private func change(_ gesture: DiagramDrag, _ size: CGSize) -> (index: Int?, mask: OcclusionMask)? {
        let start = gesture.startLocation
        let end = gesture.location
        let moved = hypot(gesture.translation.width, gesture.translation.height) >= 3
        if labels.indices.contains(selected) {
            let current = labels[selected].mask
            let box = current.rect(in: size)
            let corner = CGPoint(x: box.maxX, y: box.maxY)
            if hypot(start.x - corner.x, start.y - corner.y) < min(15, max(6, box.height * 0.45)) {
                return (selected, moved ? current.resized(by: gesture.translation, in: size) : current)
            }
        }
        if let index = labels.indices.reversed().first(where: { labels[$0].mask.rect(in: size).contains(start) }) {
            let current = labels[index].mask
            return (index, moved ? current.moved(by: gesture.translation, in: size) : current)
        }
        guard let mask = OcclusionMask(from: start, to: end, in: size) else { return nil }
        let rect = mask.rect(in: size)
        guard rect.width >= 6 && rect.height >= 6 else { return nil }
        return (nil, mask)
    }
}

/// A small, fully local example. Text positions and initial masks share the
/// same coordinate system, so all three cards are ready to preview.
private struct ExampleTriangle: View {
    private static let size = CGSize(width: 560, height: 330)
    private static let words: [(String, CGRect)] = [
        ("Height", CGRect(x: 20, y: 144, width: 108, height: 42)),
        ("Hypotenuse", CGRect(x: 336, y: 105, width: 174, height: 42)),
        ("Base", CGRect(x: 245, y: 278, width: 116, height: 42)),
    ]

    static var labels: [DiagramLabel] {
        words.compactMap { name, rect in
            guard let mask = OcclusionMask(from: rect.origin, to: CGPoint(x: rect.maxX, y: rect.maxY), in: size) else {
                return nil
            }
            return DiagramLabel(mask: mask, answer: name)
        }
    }

    var body: some View {
        let ink = Color(red: 0.16, green: 0.22, blue: 0.43)
        let triangle = Path { path in
            path.move(to: CGPoint(x: 148, y: 46))
            path.addLine(to: CGPoint(x: 148, y: 262))
            path.addLine(to: CGPoint(x: 458, y: 262))
            path.closeSubpath()
        }
        ZStack(alignment: .topLeading) {
            Color(red: 0.975, green: 0.976, blue: 1)
            triangle.fill(Color(red: 0.81, green: 0.85, blue: 1))
            triangle.stroke(ink, style: StrokeStyle(lineWidth: 4, lineJoin: .round))
            Rectangle().stroke(ink, lineWidth: 3).frame(width: 29, height: 29).position(x: 162.5, y: 247.5)
            Path { path in
                path.move(to: CGPoint(x: 333, y: 169))
                path.addLine(to: CGPoint(x: 355, y: 145))
            }.stroke(ink, lineWidth: 2)
            ForEach(Self.words.indices, id: \.self) { index in
                let (name, rect) = Self.words[index]
                Text(name).font(.system(size: 23, weight: .semibold, design: .rounded)).foregroundStyle(ink)
                    .position(x: rect.midX, y: rect.midY)
            }
        }.frame(width: Self.size.width, height: Self.size.height)
    }

    static func picture() throws -> DiagramImage {
        let renderer = ImageRenderer(content: ExampleTriangle())
        renderer.scale = 2
        let data = NSMutableData()
        guard let image = renderer.cgImage,
            let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw LibraryError("Couldn’t draw the example diagram.") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw LibraryError("Couldn’t make the example diagram.") }
        return try DiagramImage(data: data as Data)
    }
}
