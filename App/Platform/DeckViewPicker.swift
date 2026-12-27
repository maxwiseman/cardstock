#if os(macOS)
    import AppKit
    import SwiftUI

    struct DeckViewPicker: NSViewRepresentable {
        @Binding var progress: Bool

        func makeNSView(context: Context) -> Control {
            let picker = Control(frame: .zero)
            picker.segmentCount = 2
            picker.trackingMode = .selectOne
            picker.segmentDistribution = .fillEqually
            picker.setAccessibilityLabel("Deck view")
            picker.setLabel("Cards", forSegment: 0)
            picker.setToolTip("Browse cards in this deck", forSegment: 0)
            picker.setLabel("Progress", forSegment: 1)
            picker.setToolTip("Compare progress by category", forSegment: 1)
            picker.target = picker
            picker.action = #selector(Control.selectTab)
            return picker
        }

        func updateNSView(_ picker: Control, context: Context) {
            picker.progress = $progress
        }

        final class Control: NSSegmentedControl {
            var progress: Binding<Bool> = .constant(false) {
                didSet { syncSelection() }
            }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                syncSelection()
            }

            // Selecting before attachment animates the highlight from the smaller
            // inline control size. Wait for AppKit to apply the toolbar metrics.
            private func syncSelection() {
                guard window != nil else { return }
                let index = progress.wrappedValue ? 1 : 0
                guard selectedSegment != index else { return }
                NSAnimationContext.runAnimationGroup { animation in
                    animation.duration = 0
                    animation.allowsImplicitAnimation = false
                    selectedSegment = index
                }
            }

            @objc func selectTab() {
                progress.wrappedValue = selectedSegment == 1
            }
        }
    }
#endif
