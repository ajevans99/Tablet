#if os(macOS)
import AppKit

/// What the grid's table view reports beyond `NSTableViewDelegate`.
@MainActor
protocol GridTableViewDelegate: AnyObject {
    /// A click landed on `column` (a `tableColumns` index), after selection tracking finished.
    func gridTableView(_ tableView: GridTableView, didClickRow row: Int, column: Int)
    /// ⌘-click, or a click on a foreign-key cell's arrow. Return `true` if it was handled (a
    /// foreign-key jump), so selection is left alone.
    func gridTableView(_ tableView: GridTableView, commandClickedRow row: Int, column: Int) -> Bool
    /// Whether the cell holds a foreign key that can be followed: it shows an arrow on hover, and
    /// looks like a link with ⌘ held.
    func gridTableView(_ tableView: GridTableView, hasLinkAtRow row: Int, column: Int) -> Bool
    /// ← or →: move the focused cell by `delta` columns.
    func gridTableView(_ tableView: GridTableView, moveFocusBy delta: Int)
    /// Return or Enter on a selected row, or a double-click on one: shows the inspector.
    func gridTableViewOpenSelection(_ tableView: GridTableView)
    /// Edit > Copy, or a Copy item in the context menu.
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
        if row >= 0, column >= 0, event.modifierFlags.contains(.command) || isOverLinkArrow(event, row: row, column: column),
            gridDelegate?.gridTableView(self, commandClickedRow: row, column: column) == true
        {
            return
        }
        super.mouseDown(with: event)
        if row >= 0, column >= 0 {
            gridDelegate?.gridTableView(self, didClickRow: row, column: column)
            // A plain double-click shows the cell the first click focused, like Return. Shift and
            // ⌘ double-clicks only extend or trim the selection.
            let modifiers = event.modifierFlags.intersection([.shift, .command, .option, .control])
            if event.clickCount == 2, modifiers.isEmpty, isRowSelected(row) {
                gridDelegate?.gridTableViewOpenSelection(self)
            }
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

    // MARK: Foreign-key links

    /// The foreign-key cell under the pointer, by row and column identifier (columns can be
    /// dragged into a different order).
    private var hoveredLink: (row: Int, column: NSUserInterfaceItemIdentifier)?
    private var isCommandDown = false
    private var showsPointingHand = false
    private var linkTrackingArea: NSTrackingArea?
    private var flagsMonitor: Any?
    private var resignKeyObserver: NSObjectProtocol?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let linkTrackingArea { removeTrackingArea(linkTrackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        linkTrackingArea = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
        flagsMonitor = nil
        resignKeyObserver = nil
        guard let window else { return }
        // ⌘ changes the look of the cell under the pointer even while another view has focus.
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.commandKeyChanged(event.modifierFlags.contains(.command))
            return event
        }
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.setHoveredLink(nil) }
        }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        isCommandDown = event.modifierFlags.contains(.command)
        updateHoveredLink(at: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setHoveredLink(nil)
    }

    private func commandKeyChanged(_ isDown: Bool) {
        guard isDown != isCommandDown else { return }
        isCommandDown = isDown
        refreshHoveredLink()
    }

    /// Finds the link under the pointer again, after scrolling or a reload moved the rows under it.
    func refreshHoveredLink() {
        guard let window, window.isKeyWindow else { return setHoveredLink(nil) }
        updateHoveredLink(at: window.mouseLocationOutsideOfEventStream)
    }

    private func updateHoveredLink(at windowPoint: NSPoint) {
        let point = convert(windowPoint, from: nil)
        // Rows scroll on under the toolbar, where the pointer is over the toolbar instead.
        var unobscured = visibleRect
        let topInset = enclosingScrollView?.contentView.contentInsets.top ?? 0
        unobscured.origin.y += topInset
        unobscured.size.height -= topInset
        guard unobscured.contains(point) else { return setHoveredLink(nil) }
        let row = row(at: point)
        let column = displayedColumn(at: point)
        guard row >= 0, column >= 0, gridDelegate?.gridTableView(self, hasLinkAtRow: row, column: column) == true else {
            return setHoveredLink(nil)
        }
        setHoveredLink((row, tableColumns[column].identifier))
    }

    private func setHoveredLink(_ link: (row: Int, column: NSUserInterfaceItemIdentifier)?) {
        if let old = hoveredLink, old.row != link?.row || old.column != link?.column {
            linkCell(old)?.linkHighlight = .none
        }
        hoveredLink = link
        let highlight = linkHighlight(forRow: link?.row ?? -1, column: link?.column)
        if let link { linkCell(link)?.linkHighlight = highlight }
        if highlight == .link {
            NSCursor.pointingHand.set()
            showsPointingHand = true
        } else if showsPointingHand {
            NSCursor.arrow.set()
            showsPointingHand = false
        }
    }

    /// How the cell at `row` in the column with `identifier` shows its link, for a cell view
    /// that's about to be shown there.
    func linkHighlight(forRow row: Int, column identifier: NSUserInterfaceItemIdentifier?) -> ValueCellView.LinkHighlight {
        guard let hoveredLink, hoveredLink.row == row, hoveredLink.column == identifier else { return .none }
        return isCommandDown ? .link : .arrow
    }

    private func linkCell(_ link: (row: Int, column: NSUserInterfaceItemIdentifier)) -> ValueCellView? {
        let column = column(withIdentifier: link.column)
        guard column >= 0, link.row < numberOfRows else { return nil }
        return view(atColumn: column, row: link.row, makeIfNecessary: false) as? ValueCellView
    }

    private func isOverLinkArrow(_ event: NSEvent, row: Int, column: Int) -> Bool {
        guard let cell = view(atColumn: column, row: row, makeIfNecessary: false) as? ValueCellView,
            let arrow = cell.linkArrowRect
        else { return false }
        return arrow.insetBy(dx: -3, dy: -3).contains(cell.convert(event.locationInWindow, from: nil))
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

    // MARK: Accessibility

    /// Above this many rows, an accessibility client that copies the whole list of rows or
    /// children gets only the rows on screen. NSTableView otherwise builds and sends an element
    /// for every row on the main thread (about 1.4 s per million rows; 129 s for one copy on 30
    /// million), so a tool walking the tree hangs Tablet. Moving the selection scrolls, and the
    /// rows reported follow. The row count and fetches of a range of rows by index stay exact, as
    /// AppKit answers those without building every row. Smaller tables keep AppKit's behavior.
    static let accessibilityRowLimit = 10_000

    var limitsAccessibilityRows: Bool { numberOfRows > Self.accessibilityRowLimit }

    override func accessibilityRows() -> [any NSAccessibilityRow]? {
        limitsAccessibilityRows ? accessibilityVisibleRows() : super.accessibilityRows()
    }

    override func accessibilityChildren() -> [Any]? {
        guard limitsAccessibilityRows else { return super.accessibilityChildren() }
        var children = visibleRowElements
        children += accessibilityColumns() ?? []
        if let header = accessibilityHeader() { children.append(header) }
        return children
    }

    /// After Select All on a big table, the selected rows on screen rather than all of them.
    override func accessibilitySelectedRows() -> [any NSAccessibilityRow]? {
        guard selectedRowIndexes.count > Self.accessibilityRowLimit else { return super.accessibilitySelectedRows() }
        let visible = rows(in: visibleRect)
        // The visible rows' elements come in row order; they don't answer `accessibilityIndex()`.
        let elements = visibleRowElements
        guard elements.count == visible.length else { return [] }
        return zip(visible.location..., elements).filter { selectedRowIndexes.contains($0.0) }.compactMap { $0.1 as? any NSAccessibilityRow }
    }

    /// The elements of the rows on screen. AppKit declares them as `NSAccessibilityRow`, but some
    /// don't conform to it, and reading one from an array of that type crashes.
    private var visibleRowElements: [Any] {
        perform(#selector(accessibilityVisibleRows))?.takeUnretainedValue() as? [Any] ?? []
    }

    /// The table's real size, as `accessibilityRows()` may list only the rows on screen.
    override func accessibilityRowCount() -> Int { numberOfRows }

    /// AppKit reads these lists through the older attribute API too, building every row before it
    /// calls the overrides above, so they're limited here as well.
    @available(macOS, deprecated: 10.10)
    nonisolated override func accessibilityAttributeValue(_ attribute: NSAccessibility.Attribute) -> Any? {
        guard Thread.isMainThread else { return super.accessibilityAttributeValue(attribute) }
        nonisolated(unsafe) var limited: [Any]?
        MainActor.assumeIsolated {
            guard limitsAccessibilityRows else { return }
            switch attribute {
            case .rows: limited = accessibilityRows()
            case .children: limited = accessibilityChildren()
            case .selectedRows where selectedRowIndexes.count > Self.accessibilityRowLimit: limited = accessibilitySelectedRows()
            default: break
            }
        }
        return limited ?? super.accessibilityAttributeValue(attribute)
    }
}

/// A grid column. As an accessibility element, AppKit's column lists every row of the table, so
/// this limits that list the same way as the table's own (see `accessibilityRowLimit`).
final class GridTableColumn: NSTableColumn {
    // NSTableColumn answers accessibility through the older attribute API only, so that's the one
    // to override; marking the override deprecated keeps its call to super from warning.
    @available(macOS, deprecated: 10.10)
    nonisolated override func accessibilityAttributeValue(_ attribute: NSAccessibility.Attribute) -> Any? {
        if attribute == .rows, Thread.isMainThread {
            nonisolated(unsafe) var visibleRows: [any NSAccessibilityRow]?
            MainActor.assumeIsolated {
                if let table = tableView as? GridTableView, table.limitsAccessibilityRows {
                    visibleRows = table.accessibilityVisibleRows()
                }
            }
            if let visibleRows { return visibleRows }
        }
        return super.accessibilityAttributeValue(attribute)
    }
}
#endif
