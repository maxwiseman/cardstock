import CardKit
import SwiftUI

struct KnowledgeMapView: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let deck: Deck
    let start: ([String]) -> Void

    @State private var map: KnowledgeMap?
    @State private var loaded = false
    @State private var issue: String?
    @State private var centerID: String?
    @State private var requestedID: String?
    @State private var page = 0
    @State private var showList = false
    @State private var finding = false

    private struct Request: Equatable {
        let deckID: String
        let cardID: String?
        let revision: Int
    }

    var body: some View {
        Group {
            if finding {
                LinkedCardPicker(deckID: deck.id) { id in
                    finding = false
                    guard let id else { return }
                    page = 0
                    showList = false
                    if map?.nodes.contains(where: { $0.id == id }) != true {
                        // Don't leave the previous cluster's Study button active
                        // while loading a different part of the deck.
                        map = nil
                        loaded = false
                    }
                    centerID = id
                    requestedID = id
                }
            } else if let issue {
                ContentUnavailableView(
                    "Couldn’t Open Map", systemImage: "exclamationmark.triangle",
                    description: Text(issue))
            } else if let map {
                let center = map.nodes.first { $0.id == centerID } ?? map.focus
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        actions(map)
                        cluster(map, center: center)
                    }
                    .padding(18)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                }
            } else if loaded {
                ContentUnavailableView(
                    "No Linked Cards", systemImage: "point.3.connected.trianglepath.dotted",
                    description: Text(
                        "Open a card in this deck. In Quiz & Links, choose a related card and save to build your first cluster."
                    ))
            } else {
                ProgressView("Finding related cards…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: Request(deckID: deck.id, cardID: requestedID, revision: model.revision)) {
            let url = model.library.url
            let id = deck.id
            let requested = requestedID
            do {
                let value = try await Task.detached(priority: .userInitiated) {
                    let library = try Library(url: url)
                    let result = try library.knowledgeMap(in: id, centeredOn: requested)
                    if result == nil && requested != nil { return try library.knowledgeMap(in: id) }
                    return result
                }.value
                try Task.checkCancellation()
                issue = nil
                map = value
                if value?.isPartial == true || value?.nodes.contains(where: { $0.id == centerID }) != true {
                    centerID = value?.focus.id
                }
                loaded = true
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func actions(_ map: KnowledgeMap) -> some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Button("Find Card", systemImage: "magnifyingglass") { finding = true }
                .buttonStyle(.borderless)
            if !voiceOver && !typeSize.isAccessibilitySize {
                Button(
                    showList ? "Show Map" : "Show List",
                    systemImage: showList ? "point.3.connected.trianglepath.dotted" : "list.bullet"
                ) {
                    showList.toggle()
                }
                .labelStyle(.iconOnly)
                .help(showList ? "Show Map" : "Show List")
                .buttonStyle(.borderless)
            }
            if !typeSize.isAccessibilitySize { Spacer() }
            Button("Study Cluster") { start(map.studyIDs) }
                .buttonStyle(.borderedProminent)
                .disabled(map.isPartial && centerID != map.focus.id)
                .accessibilityHint("Study \(map.nodes.count) cards from this cluster.")
        }
    }

    @ViewBuilder private func cluster(_ map: KnowledgeMap, center: KnowledgeMap.Node) -> some View {
        let adjacent = map.neighbors(of: center.id)
        let next = min(page, max(0, (adjacent.count - 1) / 6))
        let group = Array(adjacent.dropFirst(next * 6).prefix(6))
        VStack(alignment: .leading, spacing: 6) {
            MathText(center.prompt, size: 18, compact: true).font(.headline).lineLimit(3)
            let count = adjacent.count == 1 ? "1 direct link" : "\(adjacent.count) direct links"
            let size = map.isPartial ? "Showing 50 nearby cards" : "\(map.nodes.count) cards in cluster"
            let forecast =
                center.recall.map { " · \($0.formatted(.percent.precision(.fractionLength(0)))) predicted recall" }
                ?? ""
            Text("\(size) · \(count)\(forecast)").font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if showList || typeSize.isAccessibilitySize || voiceOver {
            LazyVStack(spacing: 0) {
                ForEach(map.nodes) { node in
                    let selected = node.id == center.id
                    Button {
                        focus(node, in: map)
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                MathText(node.prompt, compact: true).lineLimit(3)
                                Text(
                                    selected
                                        ? "Selected"
                                        : (map.links[center.id]?.contains(node.id) == true
                                            ? "Direct link" : "In cluster")
                                )
                                .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            MasteryMark(node: node)
                        }
                        .frame(minHeight: 44)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    Divider()
                }
            }
        } else {
            Neighborhood(center: center, neighbors: group, theme: deck.theme) { node in
                focus(node, in: map)
            }
            if adjacent.count > 6 {
                HStack {
                    Button("Previous") { page = next - 1 }.disabled(next == 0)
                    Spacer()
                    Text("\(next * 6 + 1)–\(next * 6 + group.count) of \(adjacent.count) links")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Button("Next") { page = next + 1 }.disabled((next + 1) * 6 >= adjacent.count)
                }.buttonStyle(.borderless)
            }
        }
        Text("Colors show accuracy without hints over each card’s last 10 attempts. A dash means no attempts yet.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func focus(_ node: KnowledgeMap.Node, in map: KnowledgeMap) {
        page = 0
        showList = false
        centerID = node.id
        if map.isPartial { requestedID = node.id }
    }
}

private struct MasteryMark: View {
    let node: KnowledgeMap.Node
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(node.tint).frame(width: 8, height: 8)
            Text(node.percent).font(.caption.weight(.medium)).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(node.mastery == nil ? "No attempts yet" : "\(node.percent) accuracy without hints")
    }
}

extension KnowledgeMap.Node {
    fileprivate var percent: String { mastery?.formatted(.percent.precision(.fractionLength(0))) ?? "—" }
    fileprivate var tint: Color {
        guard let mastery else { return .secondary }
        if mastery >= 0.9 { return .green }
        return mastery >= 0.7 ? .orange : .red
    }
}

/// Each page shows only direct neighbors of its focal card. Stable slots
/// leave space for two lines of text and a 44 pt target on a small phone.
private struct Neighborhood: View {
    let center: KnowledgeMap.Node
    let neighbors: [KnowledgeMap.Node]
    let theme: Theme
    let select: (KnowledgeMap.Node) -> Void
    @ScaledMetric(relativeTo: .caption) private var height = 72.0

    // Centers are in fractions of the available drawing area. Unlike a
    // force-directed layout, the labels never drift into each other.
    private var slots: [CGPoint] {
        switch neighbors.count {
        case 1: return [.init(x: 0.26, y: 0.37), .init(x: 0.74, y: 0.63)]
        case 2: return [.init(x: 0.50, y: 0.25), .init(x: 0.23, y: 0.75), .init(x: 0.77, y: 0.75)]
        case 3:
            return [.init(x: 0.50, y: 0.50), .init(x: 0.50, y: 0.16), .init(x: 0.18, y: 0.76), .init(x: 0.82, y: 0.76)]
        case 4:
            return [
                .init(x: 0.50, y: 0.50), .init(x: 0.22, y: 0.17), .init(x: 0.78, y: 0.17),
                .init(x: 0.78, y: 0.83), .init(x: 0.22, y: 0.83),
            ]
        case 5:
            return [
                .init(x: 0.50, y: 0.50), .init(x: 0.28, y: 0.17), .init(x: 0.72, y: 0.17),
                .init(x: 0.83, y: 0.50), .init(x: 0.50, y: 0.83), .init(x: 0.17, y: 0.50),
            ]
        default:
            return [
                .init(x: 0.50, y: 0.50), .init(x: 0.28, y: 0.17), .init(x: 0.72, y: 0.17),
                .init(x: 0.83, y: 0.50), .init(x: 0.72, y: 0.83), .init(x: 0.28, y: 0.83), .init(x: 0.17, y: 0.50),
            ]
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let points = slots.map { CGPoint(x: $0.x * proxy.size.width, y: $0.y * proxy.size.height) }
            let width = min(148, proxy.size.width * (neighbors.count < 3 ? 0.39 : 0.29))
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    var strokes = Path()
                    for point in points.dropFirst().prefix(neighbors.count) {
                        strokes.move(to: points[0])
                        strokes.addLine(to: point)
                    }
                    context.stroke(strokes, with: .color(theme.accent.opacity(0.55)), lineWidth: 1.6)
                }
                .allowsHitTesting(false).accessibilityHidden(true)
                tile(center, selected: true)
                    .frame(width: width, height: height).position(points[0])
                ForEach(Array(neighbors.enumerated()), id: \.element.id) { index, node in
                    Button {
                        select(node)
                    } label: {
                        tile(node, selected: false).frame(width: width, height: height)
                    }
                    .buttonStyle(.plain)
                    .help(node.prompt)
                    .accessibilityHint("Explore this card’s direct links.")
                    .position(points[index + 1])
                }
            }
        }
        .frame(height: height * (neighbors.count < 3 ? 2.6 : 3.95))
        .background(theme.accent.opacity(0.055), in: .rect(cornerRadius: 20))
    }

    private func tile(_ node: KnowledgeMap.Node, selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(spacing: 4) {
            MathText(node.prompt, size: 13, centered: true, compact: true)
                .font(.caption.weight(selected ? .bold : .medium)).lineLimit(2)
                .multilineTextAlignment(.center).truncationMode(.tail)
                .frame(maxHeight: height * 0.56).clipped()
            MasteryMark(node: node)
        }
        .padding(.horizontal, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(selected ? theme.ink : Color.primary)
        .background {
            shape.fill(.background)
                .overlay(shape.fill(selected ? theme.paper : node.tint.opacity(0.055)))
                .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
        }
        .overlay(shape.strokeBorder(selected ? theme.accent : node.tint.opacity(0.4), lineWidth: selected ? 1.8 : 1))
        .contentShape(shape)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct LinkedCardPicker: View {
    @Environment(Workspace.self) private var model
    let deckID: String
    let choose: (String?) -> Void
    @FocusState private var editing: Bool
    @State private var search = ""
    @State private var page = 0
    @State private var rows = [KnowledgeMap.Node]()
    @State private var more = false
    @State private var loaded = false
    @State private var issue: String?

    private struct Request: Equatable {
        let query: String
        let page: Int
    }

    var body: some View {
        VStack {
            HStack {
                TextField("Search linked cards and categories", text: $search)
                    .textFieldStyle(.roundedBorder).focused($editing)
                Button("Cancel") { choose(nil) }.buttonStyle(.borderless)
            }
            .padding(.horizontal, 16).padding(.top, 12)
            if let issue {
                ContentUnavailableView(
                    "Couldn’t Find Cards", systemImage: "exclamationmark.triangle",
                    description: Text(issue))
            } else if loaded && rows.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                List(rows) { node in
                    Button {
                        choose(node.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            MathText(node.prompt, compact: true).lineLimit(2)
                            if let category = node.category {
                                Text(category).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
                .disabled(!loaded)
                .overlay { if !loaded { ProgressView() } }
            }
            if page > 0 || more {
                HStack {
                    Button("Previous") { page -= 1 }.disabled(page == 0)
                    Spacer()
                    Text("Page \(page + 1)").foregroundStyle(.secondary)
                    Spacer()
                    Button("Next") { page += 1 }.disabled(!more)
                }
                .padding(16)
            }
        }
        .onAppear { editing = true }
        .onChange(of: search) { page = 0 }
        .task(id: Request(query: search, page: page)) {
            let url = model.library.url
            let request = Request(query: search, page: page)
            let id = deckID
            loaded = false
            do {
                if !request.query.isEmpty { try await Task.sleep(for: .milliseconds(170)) }
                let value = try await Task.detached(priority: .userInitiated) {
                    try Library(url: url).linkedPrompts(
                        in: id, matching: request.query,
                        limit: 31, offset: request.page * 30)
                }.value
                try Task.checkCancellation()
                issue = nil
                rows = Array(value.prefix(30))
                more = value.count > 30
                loaded = true
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }
}
