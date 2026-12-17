import Foundation
import GRDB

/// Random access to the rows of one table or view, one fixed-size page at a time.
///
/// A grid asks for page *n*; the browser decides how to reach it without ever scanning from
/// the start:
///
/// 1. a background anchor scan (``SQLiteDatabase/scanAnchors(_:stride:batch:)``) records
///    the cursor that starts each page, so page *n* is a keyset seek;
/// 2. otherwise a neighboring page that is already loaded gives a cursor to continue from;
/// 3. otherwise, for rowid order, the rowid is interpolated from `min/max(rowid)`, which is
///    exact for dense rowids and approximate otherwise (``LoadedPage/isApproximate``);
/// 4. views (no key) use `LIMIT/OFFSET`.
///
/// When the anchor scan completes, the row count becomes exact and ``generation`` changes,
/// telling the grid to refetch pages that were positioned approximately.
public actor TableBrowser {
    public nonisolated let query: BrowseQuery
    public nonisolated let pageSize: Int
    private let database: SQLiteDatabase

    private struct Bounds {
        var first: RowCursor?
        var last: RowCursor?
        var count: Int
        var isExact: Bool
    }

    private var bounds: [Int: Bounds] = [:]
    /// `anchors[p]` is the cursor of the first row of page `p`, contiguous from page 0.
    private var anchors: [RowCursor] = []
    private var rowidRange: ClosedRange<Int64>?
    public private(set) var rowCount: RowCount
    /// Changes whenever previously returned approximate pages become stale.
    public private(set) var generation = 0

    public struct LoadedPage: Sendable {
        public var index: Int
        public var rows: [[Cell]]
        public var firstCursor: RowCursor?
        public var isApproximate: Bool
        public var generation: Int
        public var rowCount: RowCount
        public var elapsed: Duration
        public var strategy: String
    }

    public init(database: SQLiteDatabase, query: BrowseQuery, pageSize: Int = 256, rowCount: RowCount = .unknown) {
        self.database = database
        self.query = query
        self.pageSize = pageSize
        self.rowCount = rowCount
    }

    /// Number of rows the grid should show right now.
    public var displayRowCount: Int { rowCount.value ?? pageSize }

    /// Enables rowid interpolation for jumps that happen before anchors are available.
    public func setRowidRange(_ range: ClosedRange<Int64>?) {
        rowidRange = range
    }

    public func loadPage(_ index: Int) async throws -> LoadedPage {
        let (start, isExact, strategy) = plan(index)
        let page = try await database.fetchPage(query, start: start, limit: pageSize)
        try Task.checkCancellation()

        bounds[index] = Bounds(first: page.firstCursor, last: page.lastCursor, count: page.rows.count, isExact: isExact)
        // A short backward page means "reached the start", which says nothing about the end.
        let isForward = if case .before = start { false } else { true }
        if isExact, isForward {
            noteExtent(page: index, rows: page.rows.count, reachedEnd: page.reachedEnd)
        }
        return LoadedPage(
            index: index,
            rows: page.rows,
            firstCursor: page.firstCursor,
            isApproximate: !isExact,
            generation: generation,
            rowCount: rowCount,
            elapsed: page.elapsed,
            strategy: strategy
        )
    }

    /// Records anchors from a background scan. Returns the row count afterwards.
    @discardableResult
    public func apply(_ batch: AnchorBatch) -> RowCount {
        if batch.firstPage == anchors.count {
            anchors.append(contentsOf: batch.anchors)
        }
        if batch.isComplete {
            let hadApproximatePages = bounds.values.contains { !$0.isExact }
            rowCount = .exact(batch.rowsScanned)
            bounds = bounds.filter { $0.value.isExact }
            if hadApproximatePages || !query.supportsKeyset {
                generation += 1
            }
        } else if let current = rowCount.value, batch.rowsScanned > current, !rowCount.isExact {
            rowCount = .estimated(batch.rowsScanned)
        }
        return rowCount
    }

    // MARK: Planning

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
        if query.sort == nil, case .rowid = query.rowKey, let rowid = interpolatedRowid(page: index) {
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
