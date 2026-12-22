import Foundation
import GRDB
import Observation
import SQLiteCore

/// Receives page and row-count updates; implemented by the `NSTableView` coordinator.
protocol GridModelView: AnyObject {
    func gridModel(_ model: GridModel, didLoadRows rows: Range<Int>)
    func gridModelDidChangeRowCount(_ model: GridModel)
    func gridModelDidInvalidate(_ model: GridModel)
}

/// Paged, cached rows of one table for the grid.
///
/// The table view asks for cells synchronously; anything not cached comes back as `.loading`
/// and the page is fetched in the background, formatted off the main thread, then reloaded
/// in place. Only pages near the viewport are kept.
@Observable
final class GridModel {
    enum CellState {
        case loaded(CellContent)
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

    struct FetchStat: Equatable {
        var page: Int
        var milliseconds: Double
        var strategy: String
    }

    let description: TableDescription
    let columns: [GridColumn]
    nonisolated static let defaultPageSize = 256
    let pageSize = GridModel.defaultPageSize
    private(set) var sort: SortSpec?
    private(set) var rowCount: RowCount = .unknown
    private(set) var indexing: Indexing = .idle
    private(set) var lastFetch: FetchStat?
    private(set) var hasApproximatePages = false
    private(set) var loadError: String?

    var displayRowCount: Int { rowCount.value ?? pageSize }

    @ObservationIgnored weak var view: GridModelView?
    @ObservationIgnored private weak var session: DatabaseSession?
    @ObservationIgnored private let database: SQLiteDatabase
    @ObservationIgnored private let backgroundDatabase: SQLiteDatabase?
    @ObservationIgnored private var browser: TableBrowser
    @ObservationIgnored private var rowidRange: ClosedRange<Int64>?

    private struct GridPage {
        var rows: [[CellContent]]
        var isApproximate: Bool
    }

    @ObservationIgnored private var pages: [Int: GridPage] = [:]
    @ObservationIgnored private var inFlight: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var requestedAt: [Int: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    /// Changes whenever the row order changes, so late results from an old order are dropped.
    @ObservationIgnored private var orderToken = 0
    @ObservationIgnored private let maxCachedPages = 96
    @ObservationIgnored private var centerPage = 0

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
    init(prepared: PreparedTable, database: SQLiteDatabase, backgroundDatabase: SQLiteDatabase?, session: DatabaseSession?) {
        self.description = prepared.description
        self.columns = prepared.columns
        self.database = database
        self.backgroundDatabase = backgroundDatabase
        self.session = session
        self.browser = prepared.browser
        self.rowidRange = prepared.rowidRange
        self.rowCount = prepared.firstPage.rowCount
        self.pages[0] = GridPage(rows: prepared.contents, isApproximate: prepared.firstPage.isApproximate)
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
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
    }

    private func makeBrowser() -> TableBrowser {
        TableBrowser(database: database, query: BrowseQuery(description, sort: sort), pageSize: pageSize, rowCount: rowCount)
    }

    // MARK: Cells

    func cell(row: Int, column: Int) -> CellState {
        let index = row / pageSize
        guard let page = pages[index] else {
            loadingCellsServed += 1
            load(page: index)
            return .loading
        }
        let offset = row % pageSize
        guard offset < page.rows.count, column < page.rows[offset].count else { return .missing }
        return .loaded(page.rows[offset][column])
    }

    func isRowApproximate(_ row: Int) -> Bool {
        pages[row / pageSize]?.isApproximate ?? false
    }

    /// Makes sure the pages covering `rows`, plus one page either side, are cached or loading,
    /// and cancels fetches that scrolled far out of view.
    func prefetch(rows: Range<Int>) {
        guard !rows.isEmpty else { return }
        let first = rows.lowerBound / pageSize
        let last = max(first, (rows.upperBound - 1) / pageSize)
        centerPage = (first + last) / 2
        let lastPage = max(0, (displayRowCount - 1) / pageSize)
        for index in max(0, first - 1)...min(last + 1, lastPage) {
            load(page: index)
        }
        let keep = (first - 3)...(last + 3)
        for (index, task) in inFlight where !keep.contains(index) {
            task.cancel()
            inFlight[index] = nil
            requestedAt[index] = nil
        }
    }

    private func load(page index: Int) {
        guard pages[index] == nil, inFlight[index] == nil, index >= 0 else { return }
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
                if !(error is CancellationError), !Self.isInterrupt(error) {
                    self.loadError = error.localizedDescription
                }
            }
        }
    }

    @concurrent
    private static func format(_ rows: [[Cell]], columns: [GridColumn]) async -> [[CellContent]] {
        CellFormatter.format(rows, columns: columns)
    }

    private static func isInterrupt(_ error: any Error) -> Bool {
        (error as? DatabaseError)?.resultCode == .SQLITE_INTERRUPT
    }

    private func apply(_ loaded: TableBrowser.LoadedPage, contents: [[CellContent]]) {
        let index = loaded.index
        pages[index] = GridPage(rows: contents, isApproximate: loaded.isApproximate)
        hasApproximatePages = pages.values.contains { $0.isApproximate }
        if let requested = requestedAt.removeValue(forKey: index) {
            pageLatencies.append(.now - requested)
        }
        pageFetchTimes.append(loaded.elapsed)
        lastFetch = FetchStat(page: index, milliseconds: Telemetry.milliseconds(loaded.elapsed), strategy: loaded.strategy)
        evictDistantPages()

        if loaded.rowCount != rowCount {
            rowCount = loaded.rowCount
            view?.gridModelDidChangeRowCount(self)
            if rowCount.isExact { session?.noteRowCount(rowCount, for: description.summary.id) }
        }
        view?.gridModel(self, didLoadRows: index * pageSize ..< index * pageSize + max(contents.count, 1))
    }

    private func evictDistantPages() {
        guard pages.count > maxCachedPages else { return }
        let byDistance = pages.keys.sorted { abs($0 - centerPage) > abs($1 - centerPage) }
        for index in byDistance.prefix(pages.count - maxCachedPages) {
            pages[index] = nil
        }
    }

    // MARK: Sorting

    func setSort(_ newSort: SortSpec?) {
        guard newSort != sort else { return }
        sort = newSort
        orderToken += 1
        stop()
        pages.removeAll()
        requestedAt.removeAll()
        hasApproximatePages = false
        browser = makeBrowser()
        if newSort == nil {
            let browser = self.browser
            let range = rowidRange
            Task { await browser.setRowidRange(range) }
        }
        view?.gridModelDidInvalidate(self)
        startAnchorScan()
    }

    /// Whether sorting by `column` can use an index. Without one, every page is a full scan
    /// plus a partial sort.
    func isSortCheap(_ column: String) -> Bool {
        description.isIndexedLeading(column)
    }

    // MARK: Anchors and exact count

    private func startAnchorScan() {
        scanTask?.cancel()
        guard let backgroundDatabase else { return }
        let browser = self.browser
        let query = browser.query
        let estimate = rowCount.value
        let token = orderToken
        let table = description.ref.name
        indexing = .running(scanned: 0, estimate: estimate)
        scanTask = Task { [weak self] in
            let started = ContinuousClock.now
            do {
                for try await batch in backgroundDatabase.scanAnchors(query, stride: browser.pageSize) {
                    let count = await browser.apply(batch)
                    let generation = await browser.generation
                    guard let self, token == self.orderToken, !Task.isCancelled else { return }
                    if batch.isComplete {
                        let elapsed = ContinuousClock.now - started
                        self.indexing = .done(elapsed)
                        self.finishScan(count: count, generation: generation)
                        Telemetry.report("INDEX", [
                            "table": table,
                            "rows": batch.rowsScanned,
                            "ms": Telemetry.milliseconds(elapsed),
                            "sorted": query.sort != nil,
                        ])
                    } else {
                        self.indexing = .running(scanned: batch.rowsScanned, estimate: estimate)
                    }
                }
            } catch {
                guard let self, token == self.orderToken, !(error is CancellationError), !Self.isInterrupt(error) else { return }
                self.indexing = .failed(error.localizedDescription)
            }
        }
    }

    @ObservationIgnored private var appliedGeneration = 0

    private func finishScan(count: RowCount, generation: Int) {
        let countChanged = count != rowCount
        rowCount = count
        session?.noteRowCount(count, for: description.summary.id)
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
        let started = ContinuousClock.now
        var stages: [String: Double] = [:]
        var mark = started
        func lap(_ name: String) {
            let now = ContinuousClock.now
            stages[name] = Telemetry.milliseconds(now - mark)
            mark = now
        }
        let description = try await database.describe(summary)
        lap("describe")
        let estimate = (try? await database.estimatedRowCount(description)) ?? .unknown
        lap("estimate")
        let rowidRange = try? await database.rowidRange(description)
        lap("rowidRange")
        let browser = TableBrowser(
            database: database,
            query: BrowseQuery(description),
            pageSize: GridModel.defaultPageSize,
            rowCount: estimate
        )
        await browser.setRowidRange(rowidRange)
        let firstPage = try await browser.loadPage(0)
        lap("page0")
        let columns = GridColumn.columns(for: description)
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
