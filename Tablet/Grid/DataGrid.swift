#if os(macOS)
import AppKit
import SQLiteCore
import SwiftUI

/// The table grid: an `NSTableView` in an `NSScrollView`, virtualized by AppKit's view reuse
/// and backed by a paged ``GridModel``.
struct DataGrid: NSViewRepresentable {
    var model: GridModel
    var actions: GridActions
    @AppStorage(GridAppearance.densityKey) private var density = GridDensity.regular
    @AppStorage(GridAppearance.alternatesRowsKey) private var alternatesRows = false

    private var appearance: GridAppearance {
        GridAppearance(density: density, alternatesRows: alternatesRows)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let tableView = GridTableView()
        tableView.style = .fullWidth
        tableView.usesAutomaticRowHeights = false
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        // As is, to match the line AppKit draws under each row and follow light and dark mode.
        tableView.gridColor = .separatorColor
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.selectionHighlightStyle = .regular
        tableView.setAccessibilityLabel(String(localized: "Rows"))

        let scrollView = GridScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.contentView.postsBoundsChangedNotifications = true

        let gutter = RowGutterView()
        gutter.tableView = tableView
        tableView.gutter = gutter
        scrollView.addFloatingSubview(gutter, for: .horizontal)

        context.coordinator.actions = actions
        context.coordinator.attach(tableView: tableView, scrollView: scrollView)
        context.coordinator.apply(appearance)
        context.coordinator.setModel(model)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.actions = actions
        context.coordinator.apply(appearance)
        context.coordinator.setModel(model)
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, GridModelView, GridTableViewDelegate {
        private(set) weak var tableView: GridTableView?
        var actions = GridActions()
        /// The cell drawn with the focus ring, so it can be cleared when focus moves.
        private var drawnFocus: (row: Int, column: Int)?
        private(set) weak var scrollView: NSScrollView?
        private(set) var model: GridModel?
        private var boundsObserver: NSObjectProtocol?
        private var didAutosize = false
        /// A sort or filter changed after autosizing: widen the columns to the new first page.
        private var refitsColumnsOnFirstPage = false
        private var benchmark: ScrollBenchmark?
        private var appearance: GridAppearance?
        /// Columns whose width the user set, here or in an earlier session; autosizing leaves them.
        private var userSizedColumns = Set<Int>()
        /// Widths dragged since the last save, by column name.
        private var unsavedWidths: [String: CGFloat] = [:]
        private var widthSaveTask: Task<Void, Never>?
        private static let rowNumberColumn = NSUserInterfaceItemIdentifier("__row")
        /// Removing a sorted column clears the table view's sort descriptors, which would clear
        /// the sort of the model just attached; ignore sort changes while columns are rebuilt.
        private var isRebuildingColumns = false

        func attach(tableView: GridTableView, scrollView: NSScrollView) {
            self.tableView = tableView
            self.scrollView = scrollView
            tableView.dataSource = self
            tableView.delegate = self
            tableView.gridDelegate = self
            tableView.gutter?.label = { [weak self] row in
                self?.model?.isRowApproximate(row) == true ? "≈\(row + 1)" : String(row + 1)
            }
            tableView.frameSizeDidChange = { [weak self] in self?.layoutGutter() }
            (scrollView as? GridScrollView)?.didTile = { [weak self] in self?.layoutGutter() }
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.visibleRowsChanged() }
            }
        }

        func detach() {
            saveColumnWidths()
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
            benchmark?.cancel()
            model?.view = nil
        }

        func setModel(_ newModel: GridModel) {
            guard newModel !== model, let tableView else { return }
            saveColumnWidths()
            model?.view = nil
            model = newModel
            newModel.view = self
            didAutosize = false
            refitsColumnsOnFirstPage = false
            drawnFocus = nil
            rebuildColumns()
            autosizeColumns()
            tableView.reloadData()
            layoutGutter()
            // Unlike scroll(.zero), this respects the top inset under the toolbar.
            if tableView.numberOfRows > 0 { tableView.scrollRowToVisible(0) }
            visibleRowsChanged()
            if newModel.isPageLoaded(containing: 0) { selectPending() }
            startBenchmarkIfRequested()
        }

        // MARK: Appearance

        func apply(_ newAppearance: GridAppearance) {
            guard newAppearance != appearance, let tableView else { return }
            appearance = newAppearance
            tableView.usesAlternatingRowBackgroundColors = newAppearance.alternatesRows
            tableView.gridStyleMask = newAppearance.gridStyle
            setRowHeight(newAppearance.density.rowHeight)
            redrawGutter()
        }

        /// Changes the row height, keeping the row at the top of the view where it is.
        private func setRowHeight(_ height: CGFloat) {
            guard let tableView, let scrollView, tableView.rowHeight != height else { return }
            let clipView = scrollView.contentView
            let inset = clipView.contentInsets.top
            let topRow = tableView.row(at: NSPoint(x: 0, y: max(clipView.bounds.minY + inset, 0)))
            tableView.rowHeight = height
            if topRow > 0 {
                clipView.scroll(to: NSPoint(x: clipView.bounds.minX, y: tableView.rect(ofRow: topRow).minY - inset))
                scrollView.reflectScrolledClipView(clipView)
            }
            layoutGutter()
        }

        // MARK: Columns

        private func rebuildColumns() {
            guard let tableView, let model else { return }
            isRebuildingColumns = true
            defer { isRebuildingColumns = false }
            for column in tableView.tableColumns { tableView.removeTableColumn(column) }

            let rowNumbers = GridTableColumn(identifier: Self.rowNumberColumn)
            rowNumbers.title = ""
            rowNumbers.width = rowNumberWidth(for: model.displayRowCount)
            rowNumbers.minWidth = 36
            rowNumbers.resizingMask = []
            rowNumbers.headerToolTip = "Row number. Click to clear the sort."
            rowNumbers.headerCell.alignment = .right
            tableView.addTableColumn(rowNumbers)

            let savedWidths = ColumnWidthStore.shared.widths(database: model.databaseURL, table: model.description.ref)
            userSizedColumns = []
            for (index, column) in model.columns.enumerated() {
                let tableColumn = GridTableColumn(identifier: NSUserInterfaceItemIdentifier("c\(index)"))
                tableColumn.headerCell.attributedStringValue = ColumnHeader.title(for: column)
                tableColumn.headerCell.alignment = column.prefersTrailingAlignment ? .right : .left
                tableColumn.headerToolTip = ColumnHeader.toolTip(for: column, sortIsCheap: model.isSortCheap(column.name))
                tableColumn.minWidth = 40
                tableColumn.maxWidth = 1_000
                if let width = savedWidths[column.name] {
                    tableColumn.width = min(max(width, tableColumn.minWidth), tableColumn.maxWidth)
                    userSizedColumns.insert(index)
                } else {
                    tableColumn.width = ColumnHeader.initialWidth(for: column)
                }
                tableColumn.resizingMask = .userResizingMask
                tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.name, ascending: true)
                tableView.addTableColumn(tableColumn)
            }
            if let sort = model.sort {
                tableView.sortDescriptors = [NSSortDescriptor(key: sort.column, ascending: sort.ascending)]
            } else {
                tableView.sortDescriptors = []
            }
        }

        private func rowNumberWidth(for count: Int) -> CGFloat {
            let digits = max(3, String(max(count, 1)).count + 1)
            return CGFloat(digits) * 7 + 14
        }

        /// Sizes the pinned row numbers to the row-number column and the table's height.
        private func layoutGutter() {
            guard let tableView, let gutter = tableView.gutter, tableView.numberOfColumns > 0 else { return }
            // The column's rect, not its width: the full-width style pads the first column by 6 pt,
            // and the gutter has to cover that too so its edge meets the column's grid line.
            let width = tableView.rect(ofColumn: 0).maxX
            var frame = NSRect(x: 0, y: gutter.frame.minY, width: width, height: tableView.frame.height)
            // Floating subviews live in a container whose bounds follow the clip view's but whose
            // frame starts below the header and toolbar, so document coordinates come out shifted
            // by that inset. Measure the shift instead of assuming it.
            let shift = gutter.convert(NSPoint(x: 0, y: -gutter.frame.minY), to: tableView).y
            frame.origin.y = -shift
            if gutter.frame != frame {
                gutter.frame = frame
            }
            gutter.layoutTiles()
            (scrollView as? GridScrollView)?.layoutGutterHeader()
        }

        private func redrawGutter() {
            guard let gutter = tableView?.gutter else { return }
            gutter.layoutTiles()
            gutter.setNeedsDisplayAllRows()
        }

        private func columnIndex(_ tableColumn: NSTableColumn?) -> Int? {
            guard let raw = tableColumn?.identifier.rawValue, raw.hasPrefix("c") else { return nil }
            return Int(raw.dropFirst())
        }

        /// Sizes columns to their header and first page of content, once per table. A grid that
        /// arrives with a sort or filter (a jump, a restored window) has no rows yet, so this
        /// waits for its first page.
        private func autosizeColumns() {
            guard !didAutosize, let model, model.isPageLoaded(containing: 0) else { return }
            didAutosize = true
            fitColumns(growOnly: false)
        }

        /// Fits the columns autosizing manages (not ones the user sized) to their header and the
        /// rows at the top. With `growOnly`, used when a re-sort or re-filter brings wider values
        /// to the top (8-digit ids after sorting by value), columns only widen, so the grid
        /// doesn't jump narrower.
        private func fitColumns(growOnly: Bool) {
            guard let tableView, let model else { return }
            // Measure the rows likely on screen; typesetting is lazy and cached, so these are
            // the lines the first frame draws anyway.
            let sampleRows = min(model.displayRowCount, 60)
            for tableColumn in tableView.tableColumns {
                guard let index = columnIndex(tableColumn), !userSizedColumns.contains(index) else { continue }
                let column = model.columns[index]
                var width = ColumnHeader.title(for: column).size().width + 34
                for row in 0..<sampleRows {
                    guard case .loaded(let content) = model.cell(row: row, column: index) else { continue }
                    width = max(width, ColumnHeader.contentWidth(content))
                    if width >= 320 { break }
                }
                let fitted = min(max(width, 56), 320)
                if !growOnly || fitted > tableColumn.width {
                    tableColumn.width = fitted
                }
            }
        }

        // MARK: Column widths

        func tableViewColumnDidResize(_ notification: Notification) {
            // Only drags in the header count; autosizing and restored widths change widths too.
            guard let tableView, let model, let resizing = tableView.headerView?.resizedColumn, resizing >= 0,
                let tableColumn = notification.userInfo?["NSTableColumn"] as? NSTableColumn,
                tableView.tableColumns.indices.contains(resizing), tableView.tableColumns[resizing] === tableColumn,
                let index = columnIndex(tableColumn)
            else { return }
            userSizedColumns.insert(index)
            unsavedWidths[model.columns[index].name] = tableColumn.width
            widthSaveTask?.cancel()
            widthSaveTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                self?.saveColumnWidths()
            }
        }

        private func saveColumnWidths() {
            widthSaveTask?.cancel()
            widthSaveTask = nil
            guard let model, !unsavedWidths.isEmpty else { return }
            ColumnWidthStore.shared.save(unsavedWidths, database: model.databaseURL, table: model.description.ref)
            unsavedWidths = [:]
        }

        // MARK: Data source

        func numberOfRows(in tableView: NSTableView) -> Int {
            model?.displayRowCount ?? 0
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let model, let tableColumn else { return nil }
            if tableColumn.identifier == Self.rowNumberColumn {
                let view =
                    tableView.makeView(withIdentifier: RowNumberCellView.identifier, owner: nil) as? RowNumberCellView
                    ?? RowNumberCellView()
                view.configure(row: row, approximate: model.isRowApproximate(row))
                return view
            }
            guard let index = columnIndex(tableColumn) else { return nil }
            let view =
                tableView.makeView(withIdentifier: ValueCellView.identifier, owner: nil) as? ValueCellView
                ?? ValueCellView()
            let state = model.cell(row: row, column: index)
            let column = model.columns[index]
            view.configure(state, trailing: column.prefersTrailingAlignment, linkTarget: column.foreignKeyTarget)
            view.isFocusedCell = model.focus.map { $0.row == row && $0.column == index } ?? false
            if let gridTableView = tableView as? GridTableView {
                view.linkHighlight = gridTableView.linkHighlight(forRow: row, column: tableColumn.identifier)
            }
            if view.followLink == nil {
                view.followLink = { [weak self, weak view] in
                    guard let self, let view, let tableView = self.tableView else { return false }
                    let row = tableView.row(for: view)
                    let column = tableView.column(for: view)
                    guard row >= 0, column >= 0 else { return false }
                    return self.gridTableView(tableView, commandClickedRow: row, column: column)
                }
            }
            if case .loaded = state { model.noteRowsDisplayed() }
            return view
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            tableView.makeView(withIdentifier: GridRowView.identifier, owner: nil) as? GridRowView ?? GridRowView()
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let model, !isRebuildingColumns else { return }
            let sort = tableView.sortDescriptors.first.flatMap { descriptor in
                descriptor.key.map { SortSpec(column: $0, ascending: descriptor.ascending) }
            }
            model.setSort(sort)
        }

        func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
            if tableColumn.identifier == Self.rowNumberColumn, !tableView.sortDescriptors.isEmpty {
                tableView.sortDescriptors = []
            }
        }

        func tableView(_ tableView: NSTableView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool {
            columnIndex != 0 && newColumnIndex != 0
        }

        // MARK: Type-select

        /// Typing selects the next row whose value starts with the typed text: in the focused
        /// column, else the sorted one, else the first. Only rows already loaded around the
        /// visible ones are searched; jumping further would mean a query per keystroke.
        private var typeSelectColumn: Int? {
            guard let model, !model.columns.isEmpty else { return nil }
            if let focus = model.focus { return focus.column }
            if let sort = model.sort, let index = model.columns.firstIndex(where: { $0.name == sort.column }) {
                return index
            }
            return 0
        }

        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            guard let model, let column = typeSelectColumn else { return nil }
            return model.loadedText(row: row, column: column)
        }

        func tableView(
            _ tableView: NSTableView, nextTypeSelectMatchFromRow startRow: Int, toRow endRow: Int, for searchString: String
        ) -> Int {
            guard let model, let column = typeSelectColumn else { return -1 }
            // The search wraps when it starts after where it ends.
            let count = tableView.numberOfRows
            let ranges =
                startRow < endRow
                ? [startRow..<endRow]
                : [min(startRow, count)..<count, 0..<min(max(endRow, 0), count)]
            for range in ranges {
                if let row = model.firstLoadedRow(in: range, column: column, startingWith: searchString) { return row }
            }
            return -1
        }

        // MARK: Selection and focus

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let tableView, let model else { return }
            let row = tableView.selectedRow
            model.select(rows: tableView.selectedRowIndexes, focusRow: row >= 0 ? row : nil, column: nil)
            redrawFocus()
            redrawGutter()
        }

        func gridTableView(_ tableView: GridTableView, didClickRow row: Int, column: Int) {
            guard let model, let index = columnIndex(tableView.tableColumns[column]) else { return }
            let focusRow = tableView.isRowSelected(row) ? row : tableView.selectedRow
            model.select(rows: tableView.selectedRowIndexes, focusRow: focusRow >= 0 ? focusRow : nil, column: index)
            redrawFocus()
        }

        func gridTableView(_ tableView: GridTableView, commandClickedRow row: Int, column: Int) -> Bool {
            guard let model, let index = columnIndex(tableView.tableColumns[column]),
                model.columns[index].foreignKeyTarget != nil, let followForeignKey = actions.followForeignKey
            else { return false }
            tableView.selectRowIndexes([row], byExtendingSelection: false)
            model.select(rows: [row], focusRow: row, column: index)
            redrawFocus()
            followForeignKey(row, index, nil)
            return true
        }

        func gridTableView(_ tableView: GridTableView, hasLinkAtRow row: Int, column: Int) -> Bool {
            guard let model, actions.followForeignKey != nil, let index = columnIndex(tableView.tableColumns[column]),
                model.columns[index].foreignKeyTarget != nil, let content = model.loadedCell(row: row, column: index)
            else { return false }
            return content.kind != .null
        }

        func gridTableView(_ tableView: GridTableView, moveFocusBy delta: Int) {
            guard let model, let focus = model.focus else { return }
            // Follow the on-screen column order, which the user may have rearranged.
            let order = tableView.tableColumns.compactMap { columnIndex($0) }
            guard let position = order.firstIndex(of: focus.column) else { return }
            let target = order[min(max(position + delta, 0), order.count - 1)]
            model.select(rows: tableView.selectedRowIndexes, focusRow: focus.row, column: target)
            redrawFocus()
            if let displayed = tableView.tableColumns.firstIndex(where: { columnIndex($0) == target }) {
                tableView.scrollColumnToVisible(displayed)
            }
        }

        func gridTableViewOpenSelection(_ tableView: GridTableView) {
            actions.showInspector?()
        }

        func gridTableView(_ tableView: GridTableView, copy format: CopyFormat) {
            actions.copy?(format)
        }

        func gridTableView(_ tableView: GridTableView, menuForRow row: Int, column: Int) -> NSMenu? {
            guard let model, let index = columnIndex(tableView.tableColumns[column]) else { return nil }
            let gridColumn = model.columns[index]
            let menu = NSMenu()
            let rows = tableView.numberOfSelectedRows
            let copyTitle = rows == 1 ? String(localized: "Copy Row") : String(localized: "Copy \(rows.formatted()) Rows")
            menu.addItem(withTitle: copyTitle, action: #selector(GridTableView.copy(_:)), keyEquivalent: "")
            menu.addItem(withTitle: String(localized: "Copy with Column Names"), action: #selector(GridTableView.copyWithColumnNames(_:)), keyEquivalent: "")
            menu.addItem(withTitle: String(localized: "Copy as JSON"), action: #selector(GridTableView.copyAsJSON(_:)), keyEquivalent: "")
            menu.addItem(withTitle: String(localized: "Copy “\(gridColumn.name)” Value"), action: #selector(GridTableView.copyCell(_:)), keyEquivalent: "")
            menu.addItem(.separator())
            if actions.followForeignKey != nil {
                // A column can be part of several keys; each gets an item.
                let keys = model.description.foreignKeys.filter { $0.originColumns.contains(gridColumn.name) }
                for key in keys {
                    let title =
                        keys.count == 1
                        ? String(localized: "Open Referenced Row in \(key.destinationTable)")
                        : String(localized: "Open Referenced Row in \(key.destinationTable) (\(key.originColumns.joined(separator: ", ")))")
                    let item = NSMenuItem(title: title, action: #selector(openReferencedRow(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = [row, index, key.id]
                    menu.addItem(item)
                }
            }
            let inspect = NSMenuItem(title: String(localized: "Show in Inspector"), action: #selector(showInInspector(_:)), keyEquivalent: "")
            inspect.target = self
            menu.addItem(inspect)
            return menu
        }

        @objc private func openReferencedRow(_ sender: NSMenuItem) {
            guard let target = sender.representedObject as? [Int], target.count == 3 else { return }
            actions.followForeignKey?(target[0], target[1], target[2])
        }

        @objc private func showInInspector(_ sender: NSMenuItem) {
            actions.showInspector?()
        }

        /// Moves the focus ring to the model's focused cell.
        private func redrawFocus() {
            guard let model else { return }
            let focus = model.focus.map { (row: $0.row, column: $0.column) }
            if let drawnFocus, drawnFocus.row != focus?.row || drawnFocus.column != focus?.column {
                focusedCellView(drawnFocus)?.isFocusedCell = false
            }
            if let focus { focusedCellView(focus)?.isFocusedCell = true }
            drawnFocus = focus
        }

        private func focusedCellView(_ cell: (row: Int, column: Int)) -> ValueCellView? {
            guard let tableView, cell.row < tableView.numberOfRows,
                let displayed = tableView.tableColumns.firstIndex(where: { columnIndex($0) == cell.column })
            else { return nil }
            return tableView.view(atColumn: displayed, row: cell.row, makeIfNecessary: false) as? ValueCellView
        }

        func gridModelDidRequestSelection(_ model: GridModel) {
            // Once the query's first page is in, the row count is known; selecting a row further
            // down scrolls there and loads its page.
            guard model === self.model, model.pendingSelection != nil, model.isPageLoaded(containing: 0) else { return }
            selectPending()
        }

        func gridModelDidChangeFocus(_ model: GridModel) {
            guard model === self.model else { return }
            redrawFocus()
            if let focus = model.focus, let tableView,
                let displayed = tableView.tableColumns.firstIndex(where: { columnIndex($0) == focus.column })
            {
                tableView.scrollColumnToVisible(displayed)
            }
        }

        // MARK: Scrolling

        private func visibleRowsChanged() {
            guard let tableView, let model else { return }
            let visibleRect = tableView.visibleRect
            (scrollView as? GridScrollView)?.gutterHeader.coversTitles = visibleRect.minX > 0
            tableView.gutter?.layoutTiles()
            let visible = tableView.rows(in: visibleRect)
            model.prefetch(rows: visible.location..<visible.location + max(visible.length, 1))
            // The rows moved under the pointer.
            tableView.refreshHoveredLink()
        }

        // MARK: GridModelView

        func gridModel(_ model: GridModel, didLoadRows rows: Range<Int>) {
            guard let tableView, model === self.model else { return }
            let visible = tableView.rows(in: tableView.visibleRect)
            let visibleRange = visible.location..<visible.location + visible.length
            let update = rows.clamped(to: visibleRange)
            reconfigure(rows: update)
            if rows.lowerBound == 0, !didAutosize {
                autosizeColumns()
            } else if rows.lowerBound == 0, refitsColumnsOnFirstPage {
                refitsColumnsOnFirstPage = false
                fitColumns(growOnly: true)
            }
            tableView.gutter?.setNeedsDisplay(rows: update)
            selectPending()
            tableView.refreshHoveredLink()
        }

        func gridModel(_ model: GridModel, didChangeCellsIn rows: Range<Int>) {
            guard let tableView, model === self.model else { return }
            let visible = tableView.rows(in: tableView.visibleRect)
            reconfigure(rows: rows.clamped(to: visible.location..<visible.location + visible.length))
        }

        /// Configures the views already on screen again instead of reloading rows: no view churn.
        private func reconfigure(rows: Range<Int>) {
            guard let tableView, let model else { return }
            for row in rows {
                for column in 0..<tableView.numberOfColumns {
                    guard let view = tableView.view(atColumn: column, row: row, makeIfNecessary: false) else { continue }
                    let tableColumn = tableView.tableColumns[column]
                    if let cell = view as? ValueCellView, let index = columnIndex(tableColumn) {
                        let gridColumn = model.columns[index]
                        cell.configure(
                            model.cell(row: row, column: index), trailing: gridColumn.prefersTrailingAlignment,
                            linkTarget: gridColumn.foreignKeyTarget
                        )
                    } else if let cell = view as? RowNumberCellView {
                        cell.configure(row: row, approximate: model.isRowApproximate(row))
                    }
                }
            }
        }

        /// Selects a row the session asked for (a foreign-key target, or the row Back returns to).
        private func selectPending() {
            guard let tableView, let model, let pending = model.takePendingSelection(), pending.row < tableView.numberOfRows
            else { return }
            tableView.selectRowIndexes([pending.row], byExtendingSelection: false)
            model.select(rows: [pending.row], focusRow: pending.row, column: pending.column)
            redrawFocus()
            tableView.scrollRowToVisible(pending.row)
            gridModelDidChangeFocus(model)
            // Keep the keyboard on the grid after a jump, so the arrow keys carry on from there.
            tableView.window?.makeFirstResponder(tableView)
            guard pending.flashes else { return }
            // Once the scroll has laid out the row's view.
            let row = pending.row
            Task { [weak tableView] in
                guard let tableView, row < tableView.numberOfRows else { return }
                (tableView.rowView(atRow: row, makeIfNecessary: true) as? GridRowView)?.flash()
            }
        }

        func gridModelDidChangeRowCount(_ model: GridModel) {
            guard let tableView, model === self.model else { return }
            tableView.noteNumberOfRowsChanged()
            if let rowNumbers = tableView.tableColumn(withIdentifier: Self.rowNumberColumn) {
                rowNumbers.width = rowNumberWidth(for: model.displayRowCount)
            }
            layoutGutter()
            redrawGutter()
            visibleRowsChanged()
        }

        func gridModelDidInvalidate(_ model: GridModel) {
            guard let tableView, model === self.model else { return }
            tableView.reloadData()
            redrawGutter()
            visibleRowsChanged()
        }

        func gridModelDidChangeQuery(_ model: GridModel) {
            guard let tableView, model === self.model else { return }
            // Keep the header's sort indicator in step when the spec changed elsewhere (Stop,
            // restoration). Setting the same descriptors again is a no-op for the model.
            let descriptors = model.sort.map { [NSSortDescriptor(key: $0.column, ascending: $0.ascending)] } ?? []
            if tableView.sortDescriptors != descriptors {
                tableView.sortDescriptors = descriptors
            }
            tableView.deselectAll(nil)
            drawnFocus = nil
            refitsColumnsOnFirstPage = didAutosize
            tableView.reloadData()
            redrawGutter()
            if tableView.numberOfRows > 0 { tableView.scrollRowToVisible(0) }
            visibleRowsChanged()
        }

        // MARK: Benchmark

        private func startBenchmarkIfRequested() {
            guard benchmark == nil, let seconds = LaunchOptions.scrollBenchmarkSeconds,
                let scrollView, let model
            else { return }
            let benchmark = ScrollBenchmark(
                scrollView: scrollView, model: model, seconds: seconds,
                speed: LaunchOptions.scrollSpeed, jumpInterval: LaunchOptions.scrollJumpInterval
            )
            self.benchmark = benchmark
            benchmark.start(after: .seconds(LaunchOptions.scrollBenchmarkDelay))
        }
    }
}
#endif
