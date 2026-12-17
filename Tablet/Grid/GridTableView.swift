import AppKit

/// What the grid's table view reports beyond `NSTableViewDelegate`.
@MainActor
protocol GridTableViewDelegate: AnyObject {
    /// A click landed on `column` (a `tableColumns` index), after selection tracking finished.
    func gridTableView(_ tableView: GridTableView, didClickRow row: Int, column: Int)
    /// ⌘-click. Return `true` if it was handled (a foreign-key jump), so selection is left alone.
    func gridTableView(_ tableView: GridTableView, commandClickedRow row: Int, column: Int) -> Bool
    /// ← or →: move the focused cell by `delta` columns.
    func gridTableView(_ tableView: GridTableView, moveFocusBy delta: Int)
    /// Return or Enter on a selected row.
    func gridTableViewOpenSelection(_ tableView: GridTableView)
}

/// The grid's `NSTableView`: rows are selected as usual, and one cell of the selected row has
/// focus for the inspector, moved with ← and → or by clicking.
final class GridTableView: NSTableView {
    weak var gridDelegate: GridTableViewDelegate?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        let column = column(at: point)
        if event.modifierFlags.contains(.command), row >= 0, column >= 0,
            gridDelegate?.gridTableView(self, commandClickedRow: row, column: column) == true
        {
            return
        }
        super.mouseDown(with: event)
        if row >= 0, column >= 0 {
            gridDelegate?.gridTableView(self, didClickRow: row, column: column)
        }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        let key = event.specialKey
        guard selectedRow >= 0, modifiers.isEmpty else {
            super.keyDown(with: event)
            return
        }
        if key == .leftArrow {
            gridDelegate?.gridTableView(self, moveFocusBy: -1)
        } else if key == .rightArrow {
            gridDelegate?.gridTableView(self, moveFocusBy: 1)
        } else if key == .carriageReturn || key == .enter {
            gridDelegate?.gridTableViewOpenSelection(self)
        } else {
            super.keyDown(with: event)
        }
    }

    /// Esc clears the selection.
    override func cancelOperation(_ sender: Any?) {
        if selectedRowIndexes.isEmpty {
            super.cancelOperation(sender)
        } else {
            deselectAll(sender)
        }
    }
}
