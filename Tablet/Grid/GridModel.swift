import Foundation
import GRDB
import Observation
import SQLiteCore

/// Receives page and row-count updates; implemented by the `NSTableView` coordinator.
protocol GridModelView: AnyObject {
    func gridModel(_ model: GridModel, didLoadRows rows: Range<Int>)
    func gridModelDidChangeRowCount(_ model: GridModel)
    func gridModelDidInvalidate(_ model: GridModel)
    /// The rows were re-sorted or re-filtered: every row may have changed.
    func gridModelDidChangeQuery(_ model: GridModel)
    /// Something other than the grid moved the focused cell: the inspector's list of values, or its
    /// buttons for the rows before and after.
    func gridModelDidChangeFocus(_ model: GridModel)
    /// The session asked for a row to be selected (``GridModel/requestSelection(row:column:)``).
    func gridModelDidRequestSelection(_ model: GridModel)
    /// Cells in `rows` changed without a page load (rows kept from the previous sort or filter
    /// were dimmed or dropped): configure the views on screen again.
    func gridModel(_ model: GridModel, didChangeCellsIn rows: Range<Int>)
}

/// What the grid asks its window to do.
struct GridActions {
    /// Open the row a foreign-key cell refers to: (row, column index, and which of the column's
    /// keys by ``ForeignKeyInfo/id``, or `nil` for its first).
    var followForeignKey: ((Int, Int, Int?) -> Void)?
    /// Show the focused cell in the inspector, whichever pane that showed last.
    var showInspector: (() -> Void)?
    var copy: ((CopyFormat) -> Void)?
    /// Move to the filter field, for ⌘F on iPad, where Find in the Edit menu owns the shortcut.
    var findRows: (() -> Void)?
}

/// Paged, cached rows of one table for the grid.
///
/// The table view asks for cells synchronously; anything not cached comes back as `.loading`
/// (or, just after a re-sort or re-filter, as a row kept from before, `.stale`) and the page is
/// fetched in the background, formatted off the main thread, then reloaded
/// in place. Only pages near the viewport are kept.
@Observable
final class GridModel {
    enum CellState {
        case loaded(CellContent)
        /// A row the grid showed before a re-sort or re-filter, kept on screen until the new
        /// order's first page arrives. Dimmed once the wait is long enough to notice.
        case stale(CellContent, dimmed: Bool)
        case loading
        /// The row lies past the end of the table (the row count was an overestimate).
        case missing
    }

    enum Indexing: Equatable {
        case idle
        case running(scanned: Int, estimate: Int?)
        case done(Duration)
        case failed(String)
    }

    /// The cell the inspector shows: the selected row's focused column.
    struct Focus: Hashable {
        var row: Int
        /// Index into ``columns``.
        var column: Int
        /// How to fetch the row again; `nil` until its page has loaded.
        var locator: RowLocator?
    }

    struct FetchStat: Equatable {
        var page: Int
        var milliseconds: Double
        var strategy: String
    }

    let description: TableDescription
    let columns: [GridColumn]
    nonisolated static let defaultPageSize = 256
    let pageSize = GridModel.defaultPageSize
    /// What the grid shows: the table's rows, filtered and sorted.
    private(set) var spec: QuerySpec
    /// The last spec whose background scan finished; Stop returns to it.
    private(set) var settledSpec: QuerySpec
    private(set) var rowCount: RowCount = .unknown
    /// The whole table's row count, whatever the filters.
    private(set) var tableRowCount: RowCount
    /// Whether the background scan recorded the rows' order, so any page is a direct lookup.
    private(set) var hasSnapshot = false
    private(set) var indexing: Indexing = .idle
    private(set) var lastFetch: FetchStat?
    private(set) var hasApproximatePages = false
    private(set) var loadError: String?
    /// Selected rows, in grid order.
    private(set) var selectedRows = IndexSet()
    private(set) var focus: Focus?

    var displayRowCount: Int { rowCount.value ?? (staleRows.isEmpty ? pageSize : staleRows.count) }
    var sort: SortSpec? { spec.sort.first }
    /// Whether a sort or filter is still being worked out in the background.
    var isApplyingQuery: Bool {
        guard spec != settledSpec else { return false }
        if case .running = indexing { return true }
        return false
    }

    @ObservationIgnored weak var view: GridModelView?
    @ObservationIgnored private weak var session: DatabaseSession?
    @ObservationIgnored private var database: SQLiteDatabase
    @ObservationIgnored private var browser: TableBrowser
    @ObservationIgnored private var rowidRange: ClosedRange<Int64>?

    private struct GridPage {
        var rows: [[CellContent]]
        var keys: [[DatabaseValue]]
        var isApproximate: Bool
    }

    @ObservationIgnored private var pages: [Int: GridPage] = [:]
    /// Pages kept on screen from before the database changed, shown until they're read again.
    @ObservationIgnored private var outdatedPages: Set<Int> = []
    @ObservationIgnored private var inFlight: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var requestedAt: [Int: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    /// The database changed while the grid was out of sight; ``resume()`` reads it again.
    @ObservationIgnored private var needsReload = false
    /// The database changed during the background scan; the rows are read again once it ends.
    @ObservationIgnored private var reloadsAfterScan = false
    /// Changes whenever the row order changes, so late results from an old order are dropped.
    @ObservationIgnored private var orderToken = 0
    @ObservationIgnored private let maxCachedPages = 96
    @ObservationIgnored private var centerPage = 0
    /// The rows last reported visible by ``prefetch(rows:)``.
    @ObservationIgnored private var visibleRows = 0..<0
    /// The rows that were on screen before the last re-sort or re-filter, from row 0, shown in
    /// place of the new order's first page until it loads. At most one page.
    @ObservationIgnored private var staleRows: [[CellContent]] = []
    @ObservationIgnored private var staleRowsDimmed = false
    @ObservationIgnored private var staleDimTask: Task<Void, Never>?
    /// A sort on an index usually has its first page within a frame; dimming the old rows for
    /// that long would only flicker.
    private static let staleDimDelay = Duration.milliseconds(150)

    // Measurements for the performance harness.
    @ObservationIgnored private(set) var pageLatencies: [Duration] = []
    @ObservationIgnored private(set) var pageFetchTimes: [Duration] = []
    @ObservationIgnored private(set) var formatTimes: [Duration] = []
    @ObservationIgnored var loadingCellsServed = 0
    /// Called once, on the main queue turn after the first rows were handed to the table view.
    @ObservationIgnored var onFirstRows: (([String: Double]) -> Void)?
    @ObservationIgnored private let createdAt = ContinuousClock.now
    @ObservationIgnored private let preparedStages: [String: Double]
    @ObservationIgnored private var didDisplayRows = false

    /// Creates a grid that can draw its first page immediately.
    init(prepared: PreparedTable, database: SQLiteDatabase, session: DatabaseSession?) {
        self.description = prepared.description
        self.columns = prepared.columns
        self.database = database
        self.session = session
        self.browser = prepared.browser
        self.rowidRange = prepared.rowidRange
        self.rowCount = prepared.firstPage.rowCount
        self.tableRowCount = prepared.firstPage.rowCount
        let spec = QuerySpec(table: prepared.description.ref)
        self.spec = spec
        self.settledSpec = spec
        self.pages[0] = GridPage(
            rows: prepared.contents, keys: prepared.firstPage.rowKeys, isApproximate: prepared.firstPage.isApproximate
        )
        self.pageFetchTimes = [prepared.firstPage.elapsed]
        self.lastFetch = FetchStat(page: 0, milliseconds: Telemetry.milliseconds(prepared.firstPage.elapsed), strategy: prepared.firstPage.strategy)
        self.preparedStages = prepared.stages.reduce(into: [
            "prepareTotal": Telemetry.milliseconds(prepared.elapsed),
            "prepareFormat": Telemetry.milliseconds(prepared.formatTime),
            "page0Query": Telemetry.milliseconds(prepared.firstPage.elapsed),
        ]) { $0["prepare." + $1.key] = $1.value }
    }

    /// Starts the background anchor scan.
    func start() {
        startAnchorScan()
    }

    /// Called by the grid view when it shows loaded cells for the first time.
    func noteRowsDisplayed() {
        guard !didDisplayRows else { return }
        didDisplayRows = true
        guard let onFirstRows else { return }
        self.onFirstRows = nil
        let stages = preparedStages
        let createdAt = self.createdAt
        // The next main-queue turn runs after this layout pass has been committed.
        DispatchQueue.main.async {
            var all = stages
            all["modelCreatedToCommitted"] = Telemetry.milliseconds(ContinuousClock.now - createdAt)
            onFirstRows(all)
        }
    }

    func stop() {
        scanTask?.cancel()
        if let reloadTask {
            // Its pages and scan haven't started; ``resume()`` reloads instead.
            reloadTask.cancel()
            self.reloadTask = nil
            needsReload = true
        }
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
    }

    /// Starts the background scan again after ``stop()``, unless it had finished, and reads the
    /// rows again if the database changed meanwhile.
    func resume() {
        if needsReload { return reload() }
        switch indexing {
        case .done, .failed: break
        case .idle, .running: startAnchorScan()
        }
    }

    // MARK: Changes

    /// Reads the rows again because another connection or process changed the database, keeping
    /// the sort, filter, selection and scroll position. The rows on screen stay until their new
    /// contents arrive. While the background scan runs, waits for it to finish, so a database
    /// that changes every second can't keep a slow sort from ever completing.
    func databaseDidChange() {
        if case .running = indexing {
            reloadsAfterScan = true
        } else {
            reload()
        }
    }

    /// Notes a change for a grid that's out of sight, to read again when ``resume()`` or
    /// ``reloadIfNeeded()`` shows it.
    func markNeedsReload() {
        needsReload = true
    }

    /// Reads the rows again if the database changed while the grid was out of sight, without
    /// restarting a scan that's still running.
    func reloadIfNeeded() {
        if needsReload { reload() }
    }

    /// Reads through new connections to the same file, for when the document opened it again.
    /// The rows are read again on the next ``databaseDidChange()`` or ``resume()``.
    func reconnect(database: SQLiteDatabase) {
        self.database = database
        needsReload = true
    }

    private func reload() {
        let query = browser.query
        orderToken += 1
        stop()
        needsReload = false
        reloadsAfterScan = false
        requestedAt.removeAll()
        let shown =
            visibleRows.isEmpty ? [] : Set(visibleRows.lowerBound / pageSize...(visibleRows.upperBound - 1) / pageSize)
        pages = pages.filter { shown.contains($0.key) }
        outdatedPages = Set(pages.keys)
        hasApproximatePages = pages.values.contains { $0.isApproximate }
        hasSnapshot = false
        appliedGeneration = 0
        loadError = nil
        let browser = TableBrowser(database: database, query: query, pageSize: pageSize, rowCount: tableRowCount)
        self.browser = browser
        let database = self.database
        let description = self.description
        let token = orderToken
        reloadTask = Task { [weak self] in
            // Rows added or deleted move the rowid range that unsorted pages are placed by.
            let range = try? await database.rowidRange(description)
            if query.sort.isEmpty, !query.isFiltered { await browser.setRowidRange(range) }
            guard let self, token == self.orderToken, !Task.isCancelled else { return }
            self.reloadTask = nil
            self.rowidRange = range
            for index in shown.sorted() { self.load(page: index) }
            self.startAnchorScan()
        }
    }

    // MARK: Cells

    func cell(row: Int, column: Int) -> CellState {
        let index = row / pageSize
        guard let page = pages[index] else {
            loadingCellsServed += 1
            load(page: index)
            if row < staleRows.count, column < staleRows[row].count {
                return .stale(staleRows[row][column], dimmed: staleRowsDimmed)
            }
            return .loading
        }
        if outdatedPages.contains(index) { load(page: index) }
        let offset = row % pageSize
        guard offset < page.rows.count, column < page.rows[offset].count else { return .missing }
        return .loaded(page.rows[offset][column])
    }

    func isRowApproximate(_ row: Int) -> Bool {
        pages[row / pageSize]?.isApproximate ?? false
    }

    /// The query whose rows the grid shows, for fetching rows and values again.
    var query: BrowseQuery { browser.query }

    /// The database file, which with the table identifies remembered column widths.
    var databaseURL: URL { database.url }

    /// How to find `row` again: its key once its page has loaded, or its position for
    /// relations without a key.
    func locator(forRow row: Int) -> RowLocator? {
        guard !browser.query.rowKey.columns.isEmpty else { return .position(row) }
        guard let page = pages[row / pageSize], !page.isApproximate else { return nil }
        let offset = row % pageSize
        return offset < page.keys.count ? .key(page.keys[offset]) : nil
    }

    /// How to find a row again to copy it: by key when its page is loaded, so the copy is the
    /// row on screen even while positions are estimated; otherwise by position in query order.
    func copyLocator(forRow row: Int) -> RowLocator {
        if !browser.query.rowKey.columns.isEmpty, let page = pages[row / pageSize], row % pageSize < page.keys.count {
            return .key(page.keys[row % pageSize])
        }
        return .position(row)
    }

    /// The displayed content of a cell, if its page is loaded.
    func loadedContent(row: Int, column: Int) -> CellContent? {
        guard let page = pages[row / pageSize] else { return nil }
        let offset = row % pageSize
        guard offset < page.rows.count, column < page.rows[offset].count else { return nil }
        return page.rows[offset][column]
    }

    /// Called by the grid when its selection or focused column changes.
    func select(rows: IndexSet, focusRow: Int?, column: Int?) {
        if selectedRows != rows { selectedRows = rows }
        let newFocus = focusRow.map { row in
            Focus(row: row, column: min(max(column ?? focus?.column ?? 0, 0), columns.count - 1), locator: locator(forRow: row))
        }
        if newFocus != focus { focus = newFocus }
    }

    func isPageLoaded(containing row: Int) -> Bool { pages[row / pageSize] != nil }

    // MARK: Type-select

    /// The text of `row`'s value in `column` if its page is loaded. Never starts a load.
    func loadedText(row: Int, column: Int) -> String? {
        loadedCell(row: row, column: column)?.text
    }

    /// `row`'s value in `column` if its page is loaded. Never starts a load.
    func loadedCell(row: Int, column: Int) -> CellContent? {
        guard row >= 0, let page = pages[row / pageSize] else { return nil }
        let offset = row % pageSize
        guard offset < page.rows.count, column < page.rows[offset].count else { return nil }
        return page.rows[offset][column]
    }

    /// The first row in `rows` whose value in `column` starts with `prefix`, ignoring case and
    /// diacritics. Only pages already fetched are searched, so typing never waits on the database.
    func firstLoadedRow(in rows: Range<Int>, column: Int, startingWith prefix: String) -> Int? {
        guard !rows.isEmpty, !prefix.isEmpty, columns.indices.contains(column) else { return nil }
        let pageRange = rows.lowerBound / pageSize...(rows.upperBound - 1) / pageSize
        for index in pages.keys.sorted() where pageRange.contains(index) {
            guard let page = pages[index] else { continue }
            let base = index * pageSize
            let start = max(rows.lowerBound - base, 0)
            let end = min(rows.upperBound - base, page.rows.count)
            guard start < end else { continue }
            for offset in start..<end where column < page.rows[offset].count {
                let text = page.rows[offset][column].text
                if text.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil {
                    return base + offset
                }
            }
        }
        return nil
    }

    /// A row to select once its page loads, for example the target of a foreign-key jump.
    /// `flashes` lights the row once it's selected, to show where a jump landed.
    @ObservationIgnored private(set) var pendingSelection: (row: Int, column: Int, flashes: Bool)?

    /// Selects `row` and focuses `column` now if the row's page is loaded, or when it loads. With
    /// `flashes`, for a jump the user made, the row lights up for a moment.
    func requestSelection(row: Int, column: String?, flashes: Bool = false) {
        pendingSelection = (row, column.flatMap { name in columns.firstIndex { $0.name == name } } ?? 0, flashes)
        view?.gridModelDidRequestSelection(self)
    }

    /// The pending selection, once the first rows of the query have loaded, if the row exists.
    func takePendingSelection() -> (row: Int, column: Int, flashes: Bool)? {
        guard let pending = pendingSelection else { return nil }
        pendingSelection = nil
        return pending.row < displayRowCount ? pending : nil
    }

    /// Focuses another column of the focused row, for example from the inspector.
    func focusColumn(_ column: Int) {
        guard var focus, column != focus.column, columns.indices.contains(column) else { return }
        focus.column = column
        self.focus = focus
        view?.gridModelDidChangeFocus(self)
    }

    #if !os(macOS)
    /// Selects another row and keeps the focused column, from the inspector's sheet. Beside the
    /// inspector, the grid itself does that.
    func focusRow(_ row: Int) {
        guard let focus, hasRow(row) else { return }
        select(rows: [row], focusRow: row, column: focus.column)
        view?.gridModelDidChangeFocus(self)
    }

    /// Whether there's a `row`, as far as is known: until the background scan has counted the
    /// rows, their number can be an overestimate.
    func hasRow(_ row: Int) -> Bool {
        guard (0..<displayRowCount).contains(row) else { return false }
        guard let page = pages[row / pageSize] else { return true }
        return row % pageSize < page.rows.count
    }
    #endif

    private func refreshFocusLocator(loaded rows: Range<Int>) {
        guard var focus, focus.locator == nil, rows.contains(focus.row) else { return }
        focus.locator = locator(forRow: focus.row)
        if focus.locator != nil { self.focus = focus }
    }

    /// Makes sure the pages covering `rows`, plus one page either side, are cached or loading,
    /// and cancels fetches that scrolled far out of view.
    func prefetch(rows: Range<Int>) {
        guard !rows.isEmpty else { return }
        let first = rows.lowerBound / pageSize
        let last = max(first, (rows.upperBound - 1) / pageSize)
        centerPage = (first + last) / 2
        visibleRows = rows
        let lastPage = max(0, (displayRowCount - 1) / pageSize)
        // Until the background scan has the order, a page sorted without an index is a full
        // scan; don't run extra ones for pages nobody is looking at.
        let margin = isPagingExpensive ? 0 : 1
        for index in max(0, first - margin)...min(last + margin, lastPage) {
            load(page: index)
        }
        let keep = (first - 3)...(last + 3)
        for (index, task) in inFlight where !keep.contains(index) {
            task.cancel()
            inFlight[index] = nil
            requestedAt[index] = nil
        }
    }

    /// Fetches a page that isn't loaded, or whose rows are out of date.
    private func load(page index: Int) {
        guard pages[index] == nil || outdatedPages.contains(index), inFlight[index] == nil, index >= 0 else { return }
        let browser = self.browser
        let columns = self.columns
        let token = orderToken
        requestedAt[index] = .now
        inFlight[index] = Task { [weak self] in
            do {
                let loaded = try await browser.loadPage(index)
                let formatStart = ContinuousClock.now
                let contents = await Self.format(loaded.rows, columns: columns)
                let formatTime = ContinuousClock.now - formatStart
                guard let self, token == self.orderToken, !Task.isCancelled else { return }
                self.inFlight[index] = nil
                self.formatTimes.append(formatTime)
                self.apply(loaded, contents: contents)
            } catch {
                guard let self, token == self.orderToken else { return }
                self.inFlight[index] = nil
                self.requestedAt[index] = nil
                if !(error is CancellationError) {
                    self.loadError = error.localizedDescription
                    if index == 0 { self.dropStaleRows() }
                }
            }
        }
    }

    @concurrent
    private static func format(_ rows: [[Cell]], columns: [GridColumn]) async -> [[CellContent]] {
        CellFormatter.format(rows, columns: columns)
    }

    private func apply(_ loaded: TableBrowser.LoadedPage, contents: [[CellContent]]) {
        let index = loaded.index
        pages[index] = GridPage(rows: contents, keys: loaded.rowKeys, isApproximate: loaded.isApproximate)
        outdatedPages.remove(index)
        hasApproximatePages = pages.values.contains { $0.isApproximate }
        if let requested = requestedAt.removeValue(forKey: index) {
            pageLatencies.append(.now - requested)
        }
        pageFetchTimes.append(loaded.elapsed)
        lastFetch = FetchStat(page: index, milliseconds: Telemetry.milliseconds(loaded.elapsed), strategy: loaded.strategy)
        evictDistantPages()

        let previousDisplayCount = displayRowCount
        // The new order's first page replaces the rows kept from the old one.
        let staleCount = index == 0 ? staleRows.count : 0
        if staleCount > 0 { clearStaleRows() }
        // A page that started loading before the background scan finished carries the estimate it
        // saw then: it must not replace the exact count the scan has since found.
        if loaded.rowCount != rowCount, loaded.rowCount.isExact || !rowCount.isExact {
            rowCount = loaded.rowCount
            view?.gridModelDidChangeRowCount(self)
            if rowCount.isExact { noteTableRowCount(rowCount) }
        } else if displayRowCount != previousDisplayCount {
            view?.gridModelDidChangeRowCount(self)
        }
        let rows = index * pageSize..<index * pageSize + max(contents.count, staleCount, 1)
        refreshFocusLocator(loaded: rows)
        view?.gridModel(self, didLoadRows: rows)
    }

    private func evictDistantPages() {
        guard pages.count > maxCachedPages else { return }
        let byDistance = pages.keys.sorted { abs($0 - centerPage) > abs($1 - centerPage) }
        for index in byDistance.prefix(pages.count - maxCachedPages) {
            pages[index] = nil
            outdatedPages.remove(index)
        }
    }

    // MARK: Sorting and filtering

    func setSort(_ newSort: SortSpec?) {
        var newSpec = spec
        newSpec.sort = newSort.map { [$0] } ?? []
        apply(newSpec)
    }

    func setFilters(_ filters: [Filter]) {
        var newSpec = spec
        newSpec.filters = filters
        apply(newSpec)
    }

    /// Stops a sort or filter that's still running and goes back to the last finished one.
    func cancelQuery() {
        apply(settledSpec)
    }

    /// Shows the rows `newSpec` describes. Pages load at once; the background scan that makes
    /// every page cheap (and the count exact) starts again.
    func apply(_ newSpec: QuerySpec) {
        guard newSpec != spec else { return }
        let query: BrowseQuery
        do {
            query = try BrowseQuery(description, spec: newSpec)
        } catch {
            loadError = error.localizedDescription
            return
        }
        keepVisibleRowsAsStale()
        spec = newSpec
        orderToken += 1
        stop()
        needsReload = false
        reloadsAfterScan = false
        pages.removeAll()
        outdatedPages = []
        requestedAt.removeAll()
        hasApproximatePages = false
        loadError = nil
        lastFetch = nil
        hasSnapshot = false
        selectedRows = []
        focus = nil
        appliedGeneration = 0
        browser = TableBrowser(database: database, query: query, pageSize: pageSize, rowCount: tableRowCount)
        rowCount = newSpec.isFiltered ? .unknown : tableRowCount
        if query.sort.isEmpty, !query.isFiltered {
            let browser = self.browser
            let range = rowidRange
            Task { await browser.setRowidRange(range) }
        }
        view?.gridModelDidChangeQuery(self)
        startAnchorScan()
    }

    /// Keeps the rows on screen to show, from row 0, until the new order's first page loads, so
    /// a re-sort or re-filter doesn't blank the grid. If none of them are loaded (a second change
    /// before the first one's rows arrived), the rows kept last time stay. A grid that hasn't
    /// been on screen yet (one arriving with a jump's or a restored window's spec) keeps nothing:
    /// its first page isn't anything the user saw.
    private func keepVisibleRowsAsStale() {
        guard !visibleRows.isEmpty else { return }
        var rows: [[CellContent]] = []
        var row = visibleRows.lowerBound
        while rows.count < pageSize, let page = pages[row / pageSize], row % pageSize < page.rows.count {
            rows.append(page.rows[row % pageSize])
            row += 1
        }
        if !rows.isEmpty {
            clearStaleRows()
            staleRows = rows
        }
        // Typing a filter applies a spec per keystroke; keep the first timer so the rows still dim.
        guard !staleRows.isEmpty, !staleRowsDimmed, staleDimTask == nil else { return }
        staleDimTask = Task { [weak self] in
            try? await Task.sleep(for: Self.staleDimDelay)
            guard let self, !Task.isCancelled, !self.staleRows.isEmpty else { return }
            self.staleRowsDimmed = true
            self.view?.gridModel(self, didChangeCellsIn: 0..<self.staleRows.count)
        }
    }

    private func clearStaleRows() {
        staleRows = []
        staleRowsDimmed = false
        staleDimTask?.cancel()
        staleDimTask = nil
    }

    /// Drops the kept rows when the new order's first page can't load, so they don't pretend
    /// to be its result.
    private func dropStaleRows() {
        guard !staleRows.isEmpty else { return }
        let count = staleRows.count
        clearStaleRows()
        view?.gridModelDidChangeRowCount(self)
        view?.gridModel(self, didChangeCellsIn: 0..<count)
    }

    /// Whether sorting by `column` can use an index. Without one, every page is a full scan
    /// plus a partial sort until the background scan has a snapshot of the order.
    func isSortCheap(_ column: String) -> Bool {
        description.isIndexedLeading(column)
    }

    private var isPagingExpensive: Bool {
        guard let sort, !hasSnapshot else { return false }
        return !isSortCheap(sort.column)
    }

    private func noteTableRowCount(_ count: RowCount) {
        guard !spec.isFiltered else { return }
        tableRowCount = count
        session?.noteRowCount(count, for: description.summary.id)
    }

    // MARK: Anchors and exact count

    private func startAnchorScan() {
        scanTask?.cancel()
        let browser = self.browser
        let query = browser.query
        let estimate = query.isFiltered ? nil : rowCount.value
        let token = orderToken
        let table = description.ref.name
        indexing = .running(scanned: 0, estimate: estimate)
        scanTask = Task { [weak self] in
            let started = ContinuousClock.now
            do {
                for try await batch in browser.scan() {
                    let progress = await browser.apply(batch)
                    let count = progress.rowCount
                    guard let self, token == self.orderToken, !Task.isCancelled else { return }
                    if batch.isComplete {
                        let elapsed = ContinuousClock.now - started
                        self.indexing = .done(elapsed)
                        self.hasSnapshot = progress.hasCompleteSnapshot
                        self.finishScan(count: count, generation: progress.generation)
                        Telemetry.report(
                            "INDEX",
                            [
                                "table": table,
                                "rows": batch.rowsScanned,
                                "ms": Telemetry.milliseconds(elapsed),
                                "sorted": !query.sort.isEmpty,
                                "filtered": query.isFiltered,
                                "snapshot": progress.hasCompleteSnapshot,
                            ])
                    } else {
                        self.indexing = .running(scanned: batch.rowsScanned, estimate: estimate)
                        // A filter's matches so far: let the grid grow before the scan ends.
                        if !self.rowCount.isExact, let value = count.value, value > (self.rowCount.value ?? 0) {
                            self.rowCount = count
                            self.view?.gridModelDidChangeRowCount(self)
                        }
                    }
                }
            } catch {
                guard let self, token == self.orderToken, !(error is CancellationError) else { return }
                self.indexing = .failed(error.localizedDescription)
                if self.reloadsAfterScan { self.reload() }
            }
        }
    }

    @ObservationIgnored private var appliedGeneration = 0

    private func finishScan(count: RowCount, generation: Int) {
        defer { if reloadsAfterScan { reload() } }
        let countChanged = count != rowCount
        rowCount = count
        settledSpec = spec
        noteTableRowCount(count)
        if hasSnapshot, !inFlight.isEmpty {
            // Pages still running are full scans that started before the snapshot existed (38 s
            // on a cold 10 GB table); restarted, each is a primary-key lookup.
            for task in inFlight.values { task.cancel() }
            inFlight.removeAll()
            requestedAt.removeAll()
            if countChanged { view?.gridModelDidChangeRowCount(self) }
            view?.gridModelDidInvalidate(self)
            return
        }
        if generation != appliedGeneration {
            appliedGeneration = generation
            // Pages placed by interpolation may be off; refetch them at their exact positions.
            pages = pages.filter { !$0.value.isApproximate }
            hasApproximatePages = false
            if countChanged { view?.gridModelDidChangeRowCount(self) }
            view?.gridModelDidInvalidate(self)
        } else if countChanged {
            view?.gridModelDidChangeRowCount(self)
        }
    }
}

/// A table's description, row-count estimate and formatted first page, prepared off the main
/// thread so a grid can show rows in its first frame.
nonisolated struct PreparedTable: Sendable {
    var description: TableDescription
    var columns: [GridColumn]
    var rowidRange: ClosedRange<Int64>?
    var browser: TableBrowser
    var firstPage: TableBrowser.LoadedPage
    var contents: [[CellContent]]
    var elapsed: Duration
    var formatTime: Duration
    var stages: [String: Double]

    @concurrent
    static func prepare(_ summary: TableSummary, database: SQLiteDatabase) async throws -> PreparedTable {
        try await prepare(summary: summary, described: nil, database: database)
    }

    /// Prepares rows already described, such as a query's (``SQLiteDatabase/describeQuery(_:name:)``).
    @concurrent
    static func prepare(_ description: TableDescription, database: SQLiteDatabase) async throws -> PreparedTable {
        try await prepare(summary: description.summary, described: description, database: database)
    }

    @concurrent
    private static func prepare(summary: TableSummary, described: TableDescription?, database: SQLiteDatabase) async throws -> PreparedTable {
        let started = ContinuousClock.now
        var stages: [String: Double] = [:]
        var mark = started
        func lap(_ name: String) {
            let now = ContinuousClock.now
            stages[name] = Telemetry.milliseconds(now - mark)
            mark = now
        }
        let description = if let described { described } else { try await database.describe(summary) }
        lap("describe")
        let (estimate, rowidRange) = (try? await database.estimate(description)) ?? (.unknown, nil)
        lap("estimate")
        let browser = TableBrowser(
            database: database,
            query: BrowseQuery(description),
            pageSize: GridModel.defaultPageSize,
            rowCount: estimate
        )
        await browser.setRowidRange(rowidRange)
        let firstPage = try await browser.loadPage(0)
        lap("page0")
        let coreData = summary.kind == .table ? try? await database.coreDataStore() : nil
        let columns = GridColumn.columns(for: description, coreData: coreData)
        let formatStart = ContinuousClock.now
        let contents = CellFormatter.format(firstPage.rows, columns: columns)
        let formatTime = ContinuousClock.now - formatStart
        lap("format")
        return PreparedTable(
            description: description,
            columns: columns,
            rowidRange: rowidRange,
            browser: browser,
            firstPage: firstPage,
            contents: contents,
            elapsed: ContinuousClock.now - started,
            formatTime: formatTime,
            stages: stages
        )
    }
}
