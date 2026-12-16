import AppKit
import SwiftUI

/// The field editor handles text composition, dictation and paste. Once composition finishes,
/// its navigation commands operate on the search results.
struct ShelfSearchField: NSViewRepresentable {
    @Binding var query: String
    @Binding var focused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let navigate: (ShelfArrow) -> Void
    let openSelection: () -> Void
    let escape: () -> Void

    final class Field: NSTextField {
        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted {
                Task { @MainActor [weak self] in
                    guard let self, currentEditor() != nil else { return }
                    (delegate as? Coordinator)?.field.focused = true
                }
            }
            return accepted
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            Task { @MainActor [weak self] in
                guard let self, let window else { return }
                if window.makeFirstResponder(self), let editor = currentEditor() {
                    editor.selectedRange = NSRange(location: stringValue.utf16.count, length: 0)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var field: ShelfSearchField
        init(_ field: ShelfSearchField) { self.field = field }

        func controlTextDidEndEditing(_ notification: Notification) { field.focused = false }

        func controlTextDidChange(_ notification: Notification) {
            guard let text = notification.object as? NSTextField else { return }
            field.query = text.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveLeft(_:)): field.navigate(.left)
            case #selector(NSResponder.moveRight(_:)): field.navigate(.right)
            case #selector(NSResponder.moveUp(_:)): field.navigate(.up)
            case #selector(NSResponder.moveDown(_:)): field.navigate(.down)
            case #selector(NSResponder.insertNewline(_:)): field.openSelection()
            case #selector(NSResponder.cancelOperation(_:)): field.escape()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.font = .preferredFont(forTextStyle: .body)
        field.textColor = .labelColor
        field.placeholderString = "Search Menu bar items"
        field.setAccessibilityHelp("Use the arrow keys to select an item and Return to open it.")
        field.setAccessibilityLabel("Search Menu bar items")
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.field = self
        let dark: NSAppearance.Name = contrast == .increased ? .accessibilityHighContrastDarkAqua : .darkAqua
        let light: NSAppearance.Name = contrast == .increased ? .accessibilityHighContrastAqua : .aqua
        let appearance = NSAppearance(named: scheme == .dark ? dark : light)
        if field.appearance != appearance { field.appearance = appearance }
        if field.stringValue != query { field.stringValue = query }
    }
}
