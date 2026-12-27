import CardKit
import SwiftUI

struct StudyPrimaryButton: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    let title: LocalizedStringKey
    let theme: Theme
    let action: () -> Void

    var body: some View {
        let dark = scheme == .dark
        Button(action: action) {
            Text(title).font(.headline)
                .foregroundStyle(isEnabled ? (dark ? theme.ink : .white) : Color.primary.opacity(0.55))
                .frame(maxWidth: .infinity, minHeight: 30)
        }
        .buttonStyle(.glassProminent).buttonBorderShape(.capsule)
        .tint(dark ? theme.paper : theme.accent.mix(with: theme.ink, by: 0.52))
        .controlSize(.extraLarge)
    }
}

struct StudyRatings: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let grades: [Grade]
    let interval: (Grade) -> String
    let advance: (Grade) -> Void

    var body: some View {
        let count = typeSize.isAccessibilitySize ? 2 : grades.count
        GlassEffectContainer(spacing: 4) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: count), spacing: 8) {
                ForEach(grades, id: \.self) { grade in
                    Button {
                        advance(grade)
                    } label: {
                        VStack(spacing: 3) {
                            Text(grade.label).font(.callout.weight(.semibold))
                            Text(interval(grade)).font(.caption).foregroundStyle(.primary.opacity(0.76))
                        }
                        .lineLimit(1).minimumScaleFactor(0.68)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.horizontal, 4).padding(.vertical, 9)
                        .contentShape(.rect(cornerRadius: 18))
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
                    .keyboardShortcut(KeyEquivalent(Character(String(grade.rawValue))), modifiers: [])
                    #if os(macOS)
                        .help("\(grade.rawValue) · \(grade.label)")
                    #endif
                }
            }
        }
    }
}

struct ConfirmationButtons: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let secondary: LocalizedStringKey
    let primary: LocalizedStringKey
    let theme: Theme
    let alternate: () -> Void
    let confirm: () -> Void
    var primaryDisabled = false

    var body: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        GlassEffectContainer(spacing: 4) {
            layout {
                Button(action: alternate) {
                    Text(secondary).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.extraLarge)
                .tint(nil)
                StudyPrimaryButton(title: primary, theme: theme, action: confirm)
                    .disabled(primaryDisabled)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
