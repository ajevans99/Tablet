import AppKit
import SQLiteCore
import SwiftUI

/// The table grid: an `NSTableView` in an `NSScrollView`, virtualized by AppKit's view reuse
/// and backed by a paged ``GridModel``.
struct DataGrid: NSViewRepresentable {
    var model: GridModel

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let tableView = NSTableView()
        tableView.style = .fullWidth
        tableView.rowHeight = ValueCellView.rowHeight
        tableView.usesAutomaticRowHeights = false
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.gridStyleMask = [.solidVerticalGridLineMask]
        tableView.gridColor = NSColor.separatorColor.withAlphaComponent(0.35)
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.selectionHighlightStyle = .regular
        tableView.setAccessibilityLabel("Rows")

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.contentView.postsBoundsChangedNotifications = true

        context.coordinator.attach(tableView: tableView, scrollView: scrollView)
        context.coordinator.setModel(model)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.setModel(model)
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, GridModelView {
        private(set) weak var tableView: NSTableView?
        private(set) weak var scrollView: NSScrollView?
        private(set) var model: GridModel?
        private var boundsObserver: NSObjectProtocol?
        private var didAutosize = false
        private var benchmark: ScrollBenchmark?
        private static let rowNumberColumn = NSUserInterfaceItemIdentifier("__row")

        func attach(tableView: NSTableView, scrollView: NSScrollView) {
            self.tableView = tableView
            self.scrollView = scrollView
            tableView.dataSource = self
            tableView.delegate = self
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.visibleRowsChanged() }
            }
        }

        func detach() {
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
            benchmark?.cancel()
            model?.view = nil
        }

        func setModel(_ newModel: GridModel) {
            guard newModel !== model, let tableView else { return }
            model?.view = nil
            model = newModel
            newModel.view = self
            didAutosize = false
            rebuildColumns()
            autosizeColumns()
            tableView.reloadData()
            // Unlike scroll(.zero), this respects the top inset under the toolbar.
            if tableView.numberOfRows > 0 { tableView.scrollRowToVisible(0) }
            visibleRowsChanged()
            startBenchmarkIfRequested()
        }

        // MARK: Columns

        private func rebuildColumns() {
            guard let tableView, let model else { return }
            for column in tableView.tableColumns { tableView.removeTableColumn(column) }

            let rowNumbers = NSTableColumn(identifier: Self.rowNumberColumn)
            rowNumbers.title = ""
            rowNumbers.width = rowNumberWidth(for: model.displayRowCount)
            rowNumbers.minWidth = 36
            rowNumbers.resizingMask = []
            rowNumbers.headerToolTip = "Row number. Click to restore the table's natural order."
            rowNumbers.headerCell.alignment = .right
            tableView.addTableColumn(rowNumbers)

            for (index, column) in model.columns.enumerated() {
                let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c\(index)"))
                tableColumn.headerCell.attributedStringValue = ColumnHeader.title(for: column)
                tableColumn.headerCell.alignment = column.prefersTrailingAlignment ? .right : .left
                tableColumn.headerToolTip = ColumnHeader.toolTip(for: column, sortIsCheap: model.isSortCheap(column.name))
                tableColumn.width = ColumnHeader.initialWidth(for: column)
                tableColumn.minWidth = 40
                tableColumn.maxWidth = 1_000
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

        private func columnIndex(_ tableColumn: NSTableColumn?) -> Int? {
            guard let raw = tableColumn?.identifier.rawValue, raw.hasPrefix("c") else { return nil }
            return Int(raw.dropFirst())
        }

        /// Sizes columns to their header and first page of content, once per table.
        private func autosizeColumns() {
            guard !didAutosize, let tableView, let model else { return }
            didAutosize = true
            // Measure the rows likely on screen; typesetting is lazy and cached, so these are
            // the lines the first frame draws anyway.
            let sampleRows = min(model.displayRowCount, 60)
            for tableColumn in tableView.tableColumns {
                guard let index = columnIndex(tableColumn) else { continue }
                let column = model.columns[index]
                var width = ColumnHeader.title(for: column).size().width + 34
                for row in 0..<sampleRows {
                    guard case .loaded(let content) = model.cell(row: row, column: index) else { continue }
                    width = max(width, ColumnHeader.contentWidth(content))
                    if width >= 320 { break }
                }
                tableColumn.width = min(max(width, 56), 320)
            }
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
            view.configure(state, trailing: model.columns[index].prefersTrailingAlignment)
            if case .loaded = state { model.noteRowsDisplayed() }
            return view
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            tableView.makeView(withIdentifier: GridRowView.identifier, owner: nil) as? GridRowView ?? GridRowView()
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let model else { return }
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

        // MARK: Scrolling

        private func visibleRowsChanged() {
            guard let tableView, let model else { return }
            let visible = tableView.rows(in: tableView.visibleRect)
            model.prefetch(rows: visible.location..<visible.location + max(visible.length, 1))
        }

        // MARK: GridModelView

        func gridModel(_ model: GridModel, didLoadRows rows: Range<Int>) {
            guard let tableView, model === self.model else { return }
            let visible = tableView.rows(in: tableView.visibleRect)
            let visibleRange = visible.location..<visible.location + visible.length
            let update = rows.clamped(to: visibleRange)
            // Reconfigure the views already on screen instead of reloading rows: no view churn.
            for row in update {
                for column in 0..<tableView.numberOfColumns {
                    guard let view = tableView.view(atColumn: column, row: row, makeIfNecessary: false) else { continue }
                    let tableColumn = tableView.tableColumns[column]
                    if let cell = view as? ValueCellView, let index = columnIndex(tableColumn) {
                        cell.configure(model.cell(row: row, column: index), trailing: model.columns[index].prefersTrailingAlignment)
                    } else if let cell = view as? RowNumberCellView {
                        cell.configure(row: row, approximate: model.isRowApproximate(row))
                    }
                }
            }
            if rows.lowerBound == 0, !didAutosize {
                autosizeColumns()
            }
        }

        func gridModelDidChangeRowCount(_ model: GridModel) {
            guard let tableView, model === self.model else { return }
            tableView.noteNumberOfRowsChanged()
            if let rowNumbers = tableView.tableColumn(withIdentifier: Self.rowNumberColumn) {
                rowNumbers.width = rowNumberWidth(for: model.displayRowCount)
            }
            visibleRowsChanged()
        }

        func gridModelDidInvalidate(_ model: GridModel) {
            guard let tableView, model === self.model else { return }
            tableView.reloadData()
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
            tableView.reloadData()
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
