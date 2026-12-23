import Foundation
import GRDB

/// Random access to the rows of one table or view, one fixed-size page at a time.
///
/// A grid asks for page *n*; the browser decides how to reach it without ever scanning from
/// the start:
///
/// 1. when the background scan collected a rowid snapshot of the browse order, page *n* is
///    256 rowid lookups, however the rows are sorted or filtered;
/// 2. otherwise the scan's anchors record the cursor that starts each page, so page *n* is a
///    keyset seek;
/// 3. otherwise a neighboring page that is already loaded gives a cursor to continue from;
/// 4. otherwise, for unfiltered rowid order, the rowid is interpolated from `min/max(rowid)`,
///    which is exact for dense rowids and approximate otherwise (``LoadedPage/isApproximate``);
/// 5. views (no key) use `LIMIT/OFFSET`.
///
/// The background scan is ``scan()``. When it completes, the row count becomes exact and
/// ``generation`` changes, telling the grid to refetch pages that were positioned approximately.
public actor TableBrowser {
    public nonisolated let query: BrowseQuery
    public nonisolated let pageSize: Int
    /// Most rowids a snapshot keeps (8 bytes each). Larger results page by keyset instead.
    nonisolated let rowidSnapshotLimit: Int
    private let database: SQLiteDatabase

    private struct Bounds {
        var first: RowCursor?
        var last: RowCursor?
        var count: Int
        var isExact: Bool
    }

    private enum SnapshotState {
        case off, collecting, complete
    }

    private var bounds: [Int: Bounds] = [:]
    /// `anchors[p]` is the cursor of the first row of page `p`, contiguous from page 0.
    private var anchors: [RowCursor] = []
    /// Every rowid in browse order, contiguous from row 0, while ``snapshotState`` isn't `.off`.
    private var snapshot: [Int64] = []
    private var snapshotState: SnapshotState
    private var rowidRange: ClosedRange<Int64>?
    public private(set) var rowCount: RowCount
    /// Changes whenever previously returned approximate pages become stale.
    public private(set) var generation = 0
    /// Whether the background scan has finished, which makes the anchors and row count exact.
    private var isScanComplete = false

    public struct LoadedPage: Sendable {
        public var index: Int
        public var rows: [[Cell]]
        /// Each row's key values; empty for relations without a key.
        public var rowKeys: [[DatabaseValue]]
        public var firstCursor: RowCursor?
        public var isApproximate: Bool
        public var generation: Int
        public var rowCount: RowCount
        public var elapsed: Duration
        public var strategy: String
    }

    /// - Parameter rowCount: What's known about the table's row count. It's ignored for filtered
    ///   queries, and capped by the query's limit.
    public init(
        database: SQLiteDatabase,
        query: BrowseQuery,
        pageSize: Int = 256,
        rowCount: RowCount = .unknown,
        rowidSnapshotLimit: Int = 8_000_000
    ) {
        self.database = database
        self.query = query
        self.pageSize = pageSize
        var count = query.isFiltered ? .unknown : rowCount
        if let limit = query.limit, let value = count.value, value > limit {
            count = count.isExact ? .exact(limit) : .estimated(limit)
        }
        self.rowCount = count
        // Natural rowid order pages cheaply by keyset; anything sorted or filtered may cost a
        // scan per page, which a snapshot turns into lookups.
        let wantsSnapshot = !(query.isNaturalRowidOrder && !query.isFiltered)
        if case .rowid = query.rowKey, wantsSnapshot, rowidSnapshotLimit > 0 {
            self.rowidSnapshotLimit = rowidSnapshotLimit
            snapshotState = .collecting
        } else {
            self.rowidSnapshotLimit = 0
            snapshotState = .off
        }
    }

    /// Number of rows the grid should show right now.
    public var displayRowCount: Int { rowCount.value ?? pageSize }

    /// Whether pages now come from a complete rowid snapshot.
    public var hasCompleteSnapshot: Bool { snapshotState == .complete }

    /// Enables rowid interpolation for jumps that happen before anchors are available.
    public func setRowidRange(_ range: ClosedRange<Int64>?) {
        rowidRange = range
    }

    /// The background scan for this browser: feed each batch to ``apply(_:)``. It runs on a
    /// connection of its own, so it never delays pages.
    public nonisolated func scan() -> AsyncThrowingStream<AnchorBatch, Error> {
        database.scanAnchors(query, stride: pageSize, rowidLimit: rowidSnapshotLimit)
    }

    public func loadPage(_ index: Int) async throws -> LoadedPage {
        let allowed = rowsAllowed(onPage: index)
        guard allowed > 0 else {
            return LoadedPage(
                index: index, rows: [], rowKeys: [], firstCursor: nil, isApproximate: false, generation: generation,
                rowCount: rowCount, elapsed: .zero, strategy: "limit"
            )
        }
        let start = index * pageSize
        let scanWasComplete = isScanComplete
        var fetched = try await fetch(page: index, start: start, limit: allowed)
        // The scan can finish while the fetch is suspended. It marks approximate pages stale only
        // if their bounds are recorded, and this one's aren't yet, so place it again by anchor.
        if !fetched.isExact, !scanWasComplete, isScanComplete {
            fetched = try await fetch(page: index, start: start, limit: allowed)
        }
        try Task.checkCancellation()
        let page = fetched.page

        bounds[index] = Bounds(first: page.firstCursor, last: page.lastCursor, count: page.rows.count, isExact: fetched.isExact)
        if fetched.isExact, fetched.isForward {
            let reachedLimit = query.limit.map { start + page.rows.count >= $0 } ?? false
            let reachedSnapshotEnd =
                fetched.strategy == "snapshot" && snapshotState == .complete && start + allowed >= snapshot.count
            noteExtent(page: index, rows: page.rows.count, reachedEnd: page.reachedEnd || reachedLimit || reachedSnapshotEnd)
        }
        return LoadedPage(
            index: index,
            rows: page.rows,
            rowKeys: page.rowKeys,
            firstCursor: page.firstCursor,
            isApproximate: !fetched.isExact,
            generation: generation,
            rowCount: rowCount,
            elapsed: page.elapsed,
            strategy: fetched.strategy
        )
    }

    private struct Fetched {
        var page: Page
        var isExact: Bool
        var strategy: String
        /// False for a backward page: coming up short means it reached the start, not the end.
        var isForward: Bool
    }

    private func fetch(page index: Int, start: Int, limit: Int) async throws -> Fetched {
        if let rowids = snapshotRowids(from: start, count: limit) {
            let page = try await database.fetchRows(query, rowids: rowids)
            return Fetched(page: page, isExact: true, strategy: "snapshot", isForward: true)
        }
        let (pageStart, isExact, strategy) = plan(index)
        let page = try await database.fetchPage(query, start: pageStart, limit: limit)
        let isForward = if case .before = pageStart { false } else { true }
        return Fetched(page: page, isExact: isExact, strategy: strategy, isForward: isForward)
    }

    /// The browser's state after a scan batch, read in the same step that applied it.
    public struct ScanProgress: Sendable {
        public var rowCount: RowCount
        /// See ``TableBrowser/generation``.
        public var generation: Int
        /// See ``TableBrowser/hasCompleteSnapshot``.
        public var hasCompleteSnapshot: Bool
    }

    /// Records anchors (and snapshot rowids) from the background scan.
    @discardableResult
    public func apply(_ batch: AnchorBatch) -> ScanProgress {
        record(batch)
        return ScanProgress(rowCount: rowCount, generation: generation, hasCompleteSnapshot: hasCompleteSnapshot)
    }

    private func record(_ batch: AnchorBatch) {
        if batch.firstPage == anchors.count {
            anchors.append(contentsOf: batch.anchors)
        }
        if snapshotState == .collecting {
            snapshot.append(contentsOf: batch.rowids)
            if snapshot.count != batch.rowsScanned {
                // The scan passed the limit and stopped collecting.
                snapshotState = .off
                snapshot = []
            } else if batch.isComplete {
                snapshotState = .complete
            }
        }
        if batch.isComplete {
            isScanComplete = true
            let hadApproximatePages = bounds.values.contains { !$0.isExact }
            rowCount = .exact(batch.rowsScanned)
            bounds = bounds.filter { $0.value.isExact }
            if hadApproximatePages || !query.supportsKeyset {
                generation += 1
            }
        } else if !rowCount.isExact, batch.rowsScanned > (rowCount.value ?? 0) {
            rowCount = .estimated(batch.rowsScanned)
        }
    }

    // MARK: Planning

    private func rowsAllowed(onPage index: Int) -> Int {
        guard let limit = query.limit else { return pageSize }
        return max(0, min(pageSize, limit - index * pageSize))
    }

    private func snapshotRowids(from start: Int, count: Int) -> [Int64]? {
        guard snapshotState != .off else { return nil }
        let end = start + count
        if snapshot.count >= end {
            return Array(snapshot[start..<end])
        }
        if snapshotState == .complete, start < snapshot.count {
            return Array(snapshot[start...])
        }
        return nil
    }

    private func plan(_ index: Int) -> (PageStart, Bool, String) {
        if index < anchors.count {
            return (.atOrAfter(anchors[index]), true, "anchor")
        }
        if index == 0 {
            return (.first, true, "first")
        }
        guard query.supportsKeyset else {
            return (.offset(index * pageSize), true, "offset")
        }
        if let previous = bounds[index - 1], previous.isExact, previous.count == pageSize, let last = previous.last {
            return (.after(last), true, "keyset-forward")
        }
        if let next = bounds[index + 1], next.isExact, let first = next.first {
            return (.before(first), true, "keyset-backward")
        }
        if query.isNaturalRowidOrder, !query.isFiltered, let rowid = interpolatedRowid(page: index) {
            return (.atOrAfter(RowCursor(key: [rowid.databaseValue])), false, "interpolated")
        }
        if let previous = bounds[index - 1], let last = previous.last {
            return (.after(last), previous.isExact && previous.count == pageSize, "keyset-forward")
        }
        return (.offset(index * pageSize), true, "offset")
    }

    private func interpolatedRowid(page: Int) -> Int64? {
        guard let range = rowidRange, let total = rowCount.value, total > 0 else { return nil }
        let fraction = Double(page * pageSize) / Double(total)
        let span = Double(range.upperBound) - Double(range.lowerBound) + 1
        return range.lowerBound + Int64((fraction * span).rounded(.down))
    }

    private func noteExtent(page: Int, rows: Int, reachedEnd: Bool) {
        let end = page * pageSize + rows
        if reachedEnd {
            if !rowCount.isExact || rowCount.value != end {
                rowCount = .exact(end)
            }
        } else if !rowCount.isExact, (rowCount.value ?? 0) < end + pageSize {
            // The estimate was too low (stale stats, or unknown): keep one more page in view.
            rowCount = .estimated(end + pageSize)
        }
    }
}
