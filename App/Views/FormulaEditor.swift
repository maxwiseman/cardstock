import CardKit
import SwiftUI

struct FormulaEditor: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let deck: Deck
    let existing: Flashcard?
    @State private var draft: FormulaDraft
    @State private var card: Flashcard
    @State private var initial: (FormulaDraft, Flashcard)?
    @State private var preview: FormulaProblem?
    @State private var issue: String?
    @State private var saveError: String?
    @State private var showHelp = false
    @State private var history = false

    init(deck: Deck, existing: Flashcard? = nil, category: String? = nil) {
        self.deck = deck
        self.existing = existing
        _draft = State(initialValue: FormulaDraft(existing?.formula ?? FormulaExample.kineticEnergy.definition))
        _card = State(
            initialValue: existing
                ?? Flashcard(
                    deckID: deck.id, front: "", back: "", category: category ?? "Formulas"))
    }

    var body: some View {
        EditorFrame(
            title: existing == nil ? "New Formula" : "Edit Formula", action: existing == nil ? "Add" : "Save",
            disabled: preview == nil, hasChanges: initial.map { $0.0 != draft || $0.1 != card } ?? false,
            save: save
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    question
                    variables
                    grading
                    example
                    CategoryField(
                        deckID: deck.id,
                        name: Binding(get: { card.category ?? "" }, set: { card.category = $0 }))
                    help
                    CardDetails(card: $card)
                }
                .textFieldStyle(.roundedBorder)
                .padding(20)
            }
        }
        .onAppear { if initial == nil { initial = (draft, card) } }
        .onChange(of: draft, initial: true) { refresh() }
        .sheet(isPresented: $history) {
            if let existing { CardHistoryView(card: existing) }
        }
        .alert(
            "Couldn’t Save Formula",
            isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })
        ) {
            Button("OK") { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
        #if os(macOS)
            .frame(width: 560, height: 670)
        #endif
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Question").font(.headline)
                Spacer()
                if existing != nil {
                    Button("Card History", systemImage: "clock.arrow.circlepath") { history = true }
                        .buttonStyle(.borderless).labelStyle(.iconOnly).help("Card History")
                } else {
                    Menu("Examples") {
                        ForEach(FormulaExample.allCases, id: \.self) { item in
                            Button(item.rawValue) { draft = FormulaDraft(item.definition) }
                        }
                    }.menuStyle(.borderlessButton).fixedSize()
                }
            }
            TextField("Question", text: $draft.prompt, axis: .vertical)
                .lineLimit(2...6).labelsHidden().accessibilityLabel("Question template")
            Text("Place a variable like {{m}} wherever its value should appear.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Calculation").font(.headline).padding(.top, 4)
            TextField("Expression", text: $draft.expression)
                .labelsHidden().font(.body.monospaced()).autocorrectionDisabled()
                .accessibilityLabel("Calculation")
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                #endif
        }
    }

    private var variables: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Variables").font(.headline)
                Spacer()
                if draft.variables.count < 8 {
                    Button("Add Variable", systemImage: "plus") { draft.addVariable() }
                        .buttonStyle(.borderless).font(.callout)
                }
            }
            if !typeSize.isAccessibilitySize {
                HStack(spacing: 6) {
                    ForEach(["Name", "Min", "Max", "Step"], id: \.self) { title in
                        Text(title).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if draft.variables.count > 1 { Spacer().frame(width: 28) }
                }.font(.caption).foregroundStyle(.secondary)
            }
            ForEach($draft.variables) { $variable in
                HStack(spacing: 6) {
                    let layout =
                        typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 6))
                    layout {
                        rangeField("Name", text: $variable.name, variable: variable.name)
                        rangeField("Min", text: $variable.minimum, variable: variable.name)
                        rangeField("Max", text: $variable.maximum, variable: variable.name)
                        rangeField("Step", text: $variable.step, variable: variable.name)
                    }
                    if draft.variables.count > 1 {
                        Button {
                            let id = variable.id
                            draft.variables.removeAll { $0.id == id }
                        } label: {
                            Image(systemName: "minus.circle").frame(width: 28, height: 32).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("Remove variable \(variable.name)")
                    }
                }
            }
        }
    }

    private func rangeField(_ name: String, text: Binding<String>, variable: String) -> some View {
        HStack {
            if typeSize.isAccessibilitySize { Text(name) }
            TextField(name, text: text)
                .labelsHidden().monospacedDigit().autocorrectionDisabled()
                .accessibilityLabel("\(name) for variable \(variable)")
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                #endif
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var grading: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return layout {
            VStack(alignment: .leading, spacing: 5) {
                Text("Unit").font(.callout.weight(.medium))
                TextField("Optional", text: $draft.unit).labelsHidden()
                    .accessibilityLabel("Answer unit").autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                    #endif
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Tolerance").font(.callout.weight(.medium))
                HStack(spacing: 4) {
                    TextField("0", text: $draft.percent).labelsHidden().accessibilityLabel("Tolerance percent")
                    Text("%").foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var example: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Preview").font(.headline)
                Spacer()
                if preview != nil {
                    Button("Shuffle", systemImage: "shuffle") { refresh() }
                        .font(.callout).buttonStyle(.borderless)
                }
            }
            if let preview {
                MathText(preview.question, showsErrors: true).fixedSize(horizontal: false, vertical: true)
                Text(preview.answer).font(.title3.weight(.semibold)).monospacedDigit().textSelection(.enabled)
            } else if let issue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true).font(.callout)
            }
        }
        .padding(14)
        .background(deck.theme.accent.opacity(0.09), in: .rect(cornerRadius: 14))
    }

    private var help: some View {
        DisclosureGroup("Formula Options", isExpanded: $showHelp) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Absolute tolerance")
                    Spacer()
                    TextField("0", text: $draft.absolute).labelsHidden().frame(maxWidth: 110)
                        .accessibilityLabel("Absolute tolerance in the answer unit")
                }
                Text("The larger of the percentage and absolute margins applies. Set both to zero for an exact answer.")
                Text(
                    "Use +, −, *, /, ^, parentheses, pi, e, sqrt, abs, sin, cos, tan, ln, log10 or exp. Angles use radians."
                )
                Text("Set Min and Max to the same number for a constant. Undefined combinations are skipped.")
                Text(
                    "If you enter a unit, answers need a matching unit. Common equivalents like cm and m, km/h and m/s, or J and kJ work. Other labels must match exactly."
                )
            }
            .font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        }
    }

    private func refresh() {
        do {
            let formula = try draft.definition()
            try formula.validate()
            preview = try formula.generate()
            issue = nil
        } catch {
            preview = nil
            issue = error.localizedDescription
        }
    }

    private func save() {
        guard let preview else { return }
        do {
            if let existing, try model.library.card(existing.id) != existing {
                throw LibraryError("The card changed during editing. Reopen it to see the latest version.")
            }
            card.formula = try draft.definition()
            card.front = preview.question
            card.back = preview.answer
            try model.save(card)
            dismiss()
        } catch { saveError = error.localizedDescription }
    }
}

private struct FormulaDraft: Equatable {
    var prompt: String
    var expression: String
    var variables: [Variable]
    var unit: String
    var percent: String
    var absolute: String

    struct Variable: Equatable, Identifiable {
        let id = UUID()
        var name: String
        var minimum: String
        var maximum: String
        var step: String

        init(_ variable: FormulaVariable) {
            name = variable.name
            minimum = FormulaDraft.text(variable.minimum)
            maximum = FormulaDraft.text(variable.maximum)
            step = FormulaDraft.text(variable.step)
        }
    }

    private static func text(_ value: Double) -> String {
        let raw = String(value)
        return raw.hasSuffix(".0") ? String(raw.dropLast(2)) : raw
    }

    init(_ formula: FormulaDefinition) {
        prompt = formula.prompt
        expression = formula.expression
        variables = formula.variables.map(Variable.init)
        unit = formula.unit
        percent = Self.text(formula.tolerancePercent)
        absolute = Self.text(formula.absoluteTolerance)
    }

    mutating func addVariable() {
        let name =
            ["x", "y", "z", "n", "r", "v", "m", "a"].first { key in
                !variables.contains { $0.name == key }
            } ?? ""
        variables.append(Variable(FormulaVariable(name: name, minimum: 1, maximum: 10)))
    }

    func definition() throws -> FormulaDefinition {
        func number(_ text: String, _ field: String) throws -> Double {
            let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "−", with: "-")
            guard let value = Double(input), value.isFinite else { throw LibraryError("Enter a number for \(field).") }
            return value
        }
        let ranges = try variables.map { variable in
            try FormulaVariable(
                name: variable.name, minimum: number(variable.minimum, "\(variable.name)’s minimum"),
                maximum: number(variable.maximum, "\(variable.name)’s maximum"),
                step: number(variable.step, "\(variable.name)’s step"))
        }
        return try FormulaDefinition(
            prompt: prompt, expression: expression, variables: ranges,
            unit: unit.trimmingCharacters(in: .whitespacesAndNewlines),
            tolerancePercent: number(percent, "tolerance"), absoluteTolerance: number(absolute, "absolute tolerance"))
    }
}

private enum FormulaExample: String, CaseIterable {
    case kineticEnergy = "Kinetic energy"
    case speed = "Average speed"
    case area = "Area of a circle"
    case voltage = "Ohm’s law"

    var definition: FormulaDefinition {
        switch self {
        case .kineticEnergy:
            FormulaDefinition(
                prompt: "What is the kinetic energy of a {{m}} kg object moving at {{v}} m/s?",
                expression: "0.5 * m * v^2",
                variables: [.init(name: "m", minimum: 1, maximum: 8), .init(name: "v", minimum: 2, maximum: 16)],
                unit: "J")
        case .speed:
            FormulaDefinition(
                prompt: "A runner travels {{d}} m in {{t}} seconds. What is their average speed?",
                expression: "d / t",
                variables: [
                    .init(name: "d", minimum: 100, maximum: 400, step: 50),
                    .init(name: "t", minimum: 30, maximum: 90, step: 5),
                ],
                unit: "m/s")
        case .area:
            FormulaDefinition(
                prompt: "What is the area of a circle with a radius of {{r}} cm?",
                expression: "pi * r^2", variables: [.init(name: "r", minimum: 1, maximum: 12, step: 0.5)], unit: "cm²")
        case .voltage:
            FormulaDefinition(
                prompt: "A current of {{i}} A flows through a {{r}} Ω resistor. What is the voltage?",
                expression: "i * r",
                variables: [
                    .init(name: "i", minimum: 0.1, maximum: 2, step: 0.1),
                    .init(name: "r", minimum: 5, maximum: 100, step: 5),
                ], unit: "V")
        }
    }
}
