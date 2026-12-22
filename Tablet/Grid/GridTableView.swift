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
    /// Edit ▸ Copy, or a Copy item in the context menu.
    func gridTableView(_ tableView: GridTableView, copy format: CopyFormat)
    /// The context menu for a click on `row` and `column`, after the row was selected.
    func gridTableView(_ tableView: GridTableView, menuForRow row: Int, column: Int) -> NSMenu?
}

/// The grid's `NSTableView`: rows are selected as usual, and one cell of the selected row has
/// focus for the inspector, moved with ← and → or by clicking.
final class GridTableView: NSTableView {
    weak var gridDelegate: GridTableViewDelegate?
    /// The pinned row numbers drawn over the first column.
    weak var gutter: RowGutterView?
    var frameSizeDidChange: (() -> Void)?

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        frameSizeDidChange?()
    }

    /// The column under `point`, counting the pinned row numbers as the first column wherever
    /// they're scrolled to.
    private func displayedColumn(at point: NSPoint) -> Int {
        if let gutter, numberOfColumns > 0, point.x < visibleRect.minX + gutter.frame.width {
            return 0
        }
        return column(at: point)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        let column = displayedColumn(at: point)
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

    // MARK: Copy

    @objc func copy(_ sender: Any?) {
        gridDelegate?.gridTableView(self, copy: .rows)
    }

    @objc func copyWithColumnNames(_ sender: Any?) {
        gridDelegate?.gridTableView(self, copy: .rowsWithColumnNames)
    }

    @objc func copyAsJSON(_ sender: Any?) {
        gridDelegate?.gridTableView(self, copy: .json)
    }

    @objc func copyCell(_ sender: Any?) {
        gridDelegate?.gridTableView(self, copy: .cell)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(copyWithColumnNames(_:)), #selector(copyAsJSON(_:)), #selector(copyCell(_:)):
            numberOfSelectedRows > 0
        default:
            super.validateUserInterfaceItem(item)
        }
    }

    /// A right-click selects the row under it first, unless it's already part of the selection,
    /// as in Finder's list view.
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        let column = displayedColumn(at: point)
        guard row >= 0, column >= 0 else { return super.menu(for: event) }
        if !isRowSelected(row) {
            selectRowIndexes([row], byExtendingSelection: false)
        }
        gridDelegate?.gridTableView(self, didClickRow: row, column: column)
        return gridDelegate?.gridTableView(self, menuForRow: row, column: column)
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
