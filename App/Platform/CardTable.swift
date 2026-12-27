#if os(macOS)
    import AppKit
    import SwiftUI
    import CardKit

    /// Native table selection, column resizing and contextual actions stay with
    /// AppKit. The surrounding SwiftUI hierarchy owns navigation and sheet state.
    struct CardTable: NSViewRepresentable {
        let rows: [StudyItem]
        let version: Int
        let model: Workspace
        let isDeck: Bool
        let showsCategory: Bool

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        func makeNSView(context: Context) -> NSScrollView {
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            let table = Table()
            table.style = .inset
            table.allowsMultipleSelection = true
            table.rowHeight = isDeck ? 48 : 44
            table.intercellSpacing = NSSize(width: 10, height: 4)
            table.usesAlternatingRowBackgroundColors = !isDeck
            if isDeck {
                scroll.drawsBackground = false
                table.backgroundColor = .clear
                table.headerView = DeckColumnHeader(frame: NSRect(x: 0, y: 0, width: 0, height: 30))
            }
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            // Start at the compact width. AppKit expands flexible columns to
            // fill the viewport, but won't shrink oversized columns on first display.
            for (id, title, width) in [
                ("star", "", 32), ("front", "Front", 90), ("back", "Back", 100), ("category", "Category", 95),
                ("status", "Due", 92),
            ] {
                let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
                column.title = title
                column.minWidth = id == "star" ? 30 : 85
                column.width = CGFloat(width)
                if id == "category" {
                    column.isHidden = !showsCategory
                    column.maxWidth = 136
                }
                column.resizingMask =
                    (id == "front" || id == "back" || id == "category") ? [.autoresizingMask, .userResizingMask] : []
                table.addTableColumn(column)
            }
            let handler = context.coordinator
            table.dataSource = handler
            table.delegate = handler
            table.target = handler
            table.doubleAction = #selector(Coordinator.open)
            table.handler = handler
            table.menu = NSMenu()
            table.menu?.delegate = handler
            scroll.documentView = table
            return scroll
        }

        func updateNSView(_ nsView: NSScrollView, context: Context) {
            guard let table = nsView.documentView as? Table else { return }
            // A mounted table can still own keyboard focus behind Progress.
            table.isEnabled = context.environment.isEnabled
            if !table.isEnabled, table.window?.firstResponder === table {
                table.window?.makeFirstResponder(nil)
            }
            let old = context.coordinator.parent
            if old.showsCategory != showsCategory {
                table.tableColumn(withIdentifier: .init("category"))?.isHidden = !showsCategory
                table.sizeToFit()
            }
            guard old.version != version || old.showsCategory != showsCategory
                || old.rows.map(\.id) != rows.map(\.id) else { return }
            let selected = Set(
                table.selectedRowIndexes.compactMap { old.rows.indices.contains($0) ? old.rows[$0].id : nil })
            context.coordinator.parent = self
            table.reloadData()
            let restored = IndexSet(rows.indices.filter { selected.contains(rows[$0].id) })
            table.selectRowIndexes(restored, byExtendingSelection: false)
        }

        // Keep AppKit's column dragging and resize handles, but let the deck
        // background show through the column titles and between rows.
        final class DeckColumnHeader: NSTableHeaderView {
            override var isOpaque: Bool { false }

            override func draw(_ dirtyRect: NSRect) {
                guard let tableView else { return }
                for (index, column) in tableView.tableColumns.enumerated() {
                    let rect = headerRect(ofColumn: index)
                    guard !column.isHidden, rect.intersects(dirtyRect) else { continue }
                    let text = NSAttributedString(string: column.title, attributes: [
                        .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                        .foregroundColor: NSColor.secondaryLabelColor,
                    ])
                    text.draw(at: NSPoint(x: rect.minX + 5, y: floor(rect.midY - text.size().height / 2)))
                    if index > 1 {
                        NSColor.separatorColor.setFill()
                        NSRect(x: rect.minX, y: rect.midY - 7, width: 1, height: 14).fill()
                    }
                }
            }
        }

        final class DeckRow: NSTableRowView {
            override func drawBackground(in dirtyRect: NSRect) {
                super.drawBackground(in: dirtyRect)
                NSColor.separatorColor.setFill()
                NSRect(x: 48, y: bounds.maxY - 0.5, width: max(0, bounds.width - 54), height: 0.5).fill()
            }
        }

        final class Table: NSTableView {
            weak var handler: Coordinator?
            override func keyDown(with event: NSEvent) {
                guard isEnabled else { return }
                switch event.keyCode {
                case 36, 49: handler?.open()
                case 51, 117: handler?.deleteCard()
                default: super.keyDown(with: event)
                }
            }
            override func menu(for event: NSEvent) -> NSMenu? {
                let clicked = row(at: convert(event.locationInWindow, from: nil))
                guard clicked >= 0 else { return nil }
                if !selectedRowIndexes.contains(clicked) {
                    selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
                }
                return super.menu(for: event)
            }
        }

        final class CardCell: NSTableCellView {
            var equation: String?
            override var backgroundStyle: NSView.BackgroundStyle {
                didSet { if backgroundStyle != oldValue { updateEquation() } }
            }
            override func viewDidChangeEffectiveAppearance() {
                super.viewDidChangeEffectiveAppearance()
                updateEquation()
            }
            func updateEquation() {
                guard let equation, let textField, let font = textField.font else { return }
                let color: NSColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .labelColor
                if let rich = Formula.attributed(equation, font: font, color: color) {
                    textField.attributedStringValue = rich
                } else {
                    textField.stringValue = equation
                }
            }
        }

        final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource, NSMenuDelegate {
            var parent: CardTable
            weak var table: NSTableView?
            init(_ parent: CardTable) { self.parent = parent }
            var selection: Flashcard? {
                guard let index = table?.selectedRow, parent.rows.indices.contains(index) else { return nil }
                return parent.rows[index].card
            }

            func numberOfRows(in tableView: NSTableView) -> Int {
                table = tableView
                return parent.rows.count
            }

            func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
                guard parent.isDeck else { return nil }
                let id = NSUserInterfaceItemIdentifier("DeckRow")
                let view = tableView.makeView(withIdentifier: id, owner: nil) as? DeckRow ?? DeckRow()
                view.identifier = id
                return view
            }

            func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
                guard let id = tableColumn?.identifier, parent.rows.indices.contains(row) else { return nil }
                let item = parent.rows[row]
                let card = item.card
                if id.rawValue == "star" {
                    let button = NSButton(
                        image: NSImage(
                            systemSymbolName: card.starred ? "star.fill" : "star",
                            accessibilityDescription: card.starred ? "Unstar" : "Star")!,
                        target: self, action: #selector(toggle(_:)))
                    button.tag = row
                    button.isBordered = false
                    button.contentTintColor = card.starred ? .systemOrange : .tertiaryLabelColor
                    button.toolTip = card.starred ? "Unstar" : "Star"
                    return button
                }
                let cell = tableView.makeView(withIdentifier: id, owner: nil) as? CardCell ?? CardCell()
                if cell.textField == nil {
                    cell.identifier = id
                    let wrap = parent.isDeck && (id.rawValue == "front" || id.rawValue == "back")
                    let label = wrap ? NSTextField(wrappingLabelWithString: "") : NSTextField(labelWithString: "")
                    label.translatesAutoresizingMaskIntoConstraints = false
                    label.maximumNumberOfLines = wrap ? 2 : 1
                    label.cell?.truncatesLastVisibleLine = true
                    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                    cell.addSubview(label)
                    cell.textField = label
                    NSLayoutConstraint.activate([
                        label.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                        label.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
                        label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    ])
                }
                let text =
                    switch id.rawValue {
                    case "front": card.questionPreview
                    case "back": card.answerPreview
                    case "category": card.category ?? "—"
                    default: item.status
                    }
                let label = text.replacingOccurrences(of: "\n", with: " ")
                let color: NSColor = id.rawValue == "front" ? .labelColor : .secondaryLabelColor
                let font = NSFont.systemFont(
                    ofSize: id.rawValue == "status" ? 12 : 13,
                    weight: id.rawValue == "front" ? .medium : .regular)
                cell.textField?.font = font
                cell.textField?.textColor = color
                if id.rawValue == "front" || id.rawValue == "back", MathMarkup(label).hasMath {
                    cell.equation = label
                    cell.updateEquation()
                } else {
                    cell.equation = nil
                    cell.textField?.stringValue = label
                }
                cell.textField?.setAccessibilityLabel(label)
                cell.toolTip = text
                return cell
            }

            func menuNeedsUpdate(_ menu: NSMenu) {
                menu.removeAllItems()
                guard let selection else { return }
                if parent.model.selected != nil {
                    menu.addItem(withTitle: "Categorize Cards…", action: #selector(categorize), keyEquivalent: "")
                        .target = self
                }
                if (table?.numberOfSelectedRows ?? 0) > 1 { return }
                for (title, action) in [
                    ("Edit Card…", #selector(open)),
                    (selection.starred ? "Unstar" : "Star", #selector(star)),
                    ("Delete Card…", #selector(deleteCard)),
                ] {
                    menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
                }
            }

            @objc func categorize() {
                guard let table, let deck = parent.model.selected?.deck else { return }
                let ids = table.selectedRowIndexes.filter { parent.rows.indices.contains($0) }.map {
                    parent.rows[$0].id
                }
                parent.model.sheet = .categorize(deck, Set(ids))
            }
            @objc func open() { if let selection { parent.model.sheet = .card(selection) } }
            @objc func star() { if let selection { parent.model.toggleStar(selection) } }
            @objc func deleteCard() { if let selection { parent.model.removal = .card(selection) } }
            @objc func toggle(_ sender: NSButton) {
                if parent.rows.indices.contains(sender.tag) { parent.model.toggleStar(parent.rows[sender.tag].card) }
            }
        }
    }
#endif
