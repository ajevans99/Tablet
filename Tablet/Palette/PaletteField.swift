#if os(macOS)
import AppKit
import SwiftUI

/// The palette's text field. AppKit-backed so it can take first responder from the grid as soon
/// as it appears, and so ↑, ↓, Return and Esc reach the palette instead of the field editor.
struct PaletteField: NSViewRepresentable {
    @Binding var text: String
    var prompt: String
    var onMove: (Int) -> Void
    var onSubmit: () -> Void
    var onCancel: () -> Void

    func makeNSView(context: Context) -> FocusingTextField {
        let field = FocusingTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .preferredFont(forTextStyle: .title3)
        field.placeholderString = prompt
        field.delegate = context.coordinator
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setAccessibilityLabel(String(localized: "Jump to"))
        field.setAccessibilityHelp("Use the Up Arrow and Down Arrow keys to choose an item, then press Return to open it.")
        return field
    }

    func updateNSView(_ field: FocusingTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PaletteField

        init(parent: PaletteField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1)
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1)
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit()
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            default: return false
            }
            return true
        }
    }
}

/// Takes first responder when it appears and hands it back (usually to the grid) when it goes.
final class FocusingTextField: NSTextField {
    private weak var previousResponder: NSView?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            previousResponder = window.firstResponder as? NSView
            window.makeFirstResponder(self)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, let window {
            let previous = previousResponder
            DispatchQueue.main.async { [weak self] in
                // Only if nothing else took the keyboard (SwiftUI may already have resigned the
                // field, leaving the window itself as first responder).
                let responder = window.firstResponder
                guard responder == nil || responder === window || responder === self || (responder as? NSText)?.delegate === self
                else { return }
                // After a jump to another table the grid may have been replaced, so fall back to
                // whichever grid the window shows now.
                let target = previous?.window === window ? previous : window.contentView?.firstDescendant(of: GridTableView.self)
                if let target { window.makeFirstResponder(target) }
            }
        }
        super.viewWillMove(toWindow: newWindow)
    }
}

extension NSView {
    func firstDescendant<View: NSView>(of type: View.Type) -> View? {
        for subview in subviews {
            if let match = subview as? View ?? subview.firstDescendant(of: type) { return match }
        }
        return nil
    }
}
#endif
