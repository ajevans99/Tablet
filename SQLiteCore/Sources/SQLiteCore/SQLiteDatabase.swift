public import Foundation
public import GRDB
import Synchronization
import os

/// How a database file is opened. Both modes are read-only; neither ever writes to the file.
public enum OpenMode: String, Sendable, Hashable, CaseIterable {
    /// `SQLITE_OPEN_READONLY`. Sees committed data in the `-wal` file, which means WAL
    /// databases need access to their `-wal` and `-shm` sidecars.
    case readOnly
    /// `file:…?immutable=1`. SQLite assumes nothing can change the file: no locks, no
    /// sidecars, no change detection. Content still sitting in the `-wal` file is ignored,
    /// so a WAL database can show stale data, and a file changed by another process while open
    /// can return wrong results. Useful when sidecars are inaccessible.
    case immutable
}

/// Metadata shown in the inspector.
public struct DatabaseInfo: Sendable, Hashable {
    public var sqliteVersion: String
    public var journalMode: String
    public var pageSize: Int
    public var pageCount: Int
    public var freelistCount: Int
    public var encoding: String
    public var userVersion: Int
    public var applicationID: Int
    public var fileSize: Int64?
}

public enum RowCount: Sendable, Hashable {
    case exact(Int)
    case estimated(Int)
    case unknown

    public var value: Int? {
        switch self {
        case .exact(let n), .estimated(let n): n
        case .unknown: nil
        }
    }

    public var isExact: Bool {
        if case .exact = self { true } else { false }
    }
}

/// A page of rows fetched from a ``BrowseQuery``.
public struct Page: Sendable {
    public var rows: [[Cell]]
    /// Each row's key values, in ``RowKey/columns`` order; empty for relations without a key.
    public var rowKeys: [[DatabaseValue]]
    public var firstCursor: RowCursor?
    public var lastCursor: RowCursor?
    /// Fewer rows than requested came back, so the scan reached the end in its direction.
    public var reachedEnd: Bool
    public var elapsed: Duration
}

/// A read-only connection to one SQLite file.
///
/// Uses a GRDB `DatabaseQueue`, never a `DatabasePool`: pools switch databases to WAL mode,
/// which would modify the user's file. All reads go through one serial connection, in the order
/// they're made; ``makeBackgroundConnection()`` opens another one for work that mustn't wait
/// behind them, or hold them up.
public final class SQLiteDatabase: Sendable {
    public let url: URL
    public let mode: OpenMode
    public let header: DatabaseFileHeader
    let queue: DatabaseQueue
    /// Shared with ``makeBackgroundConnection()``'s connections.
    let schemaCache: SchemaCache
    /// Every connection to the file, shared like ``schemaCache``.
    private let connections: Connections

    private final class Connections: Sendable {
        private struct Connection { weak var queue: DatabaseQueue? }
        private let queues = Mutex<[Connection]>([])

        func add(_ queue: DatabaseQueue) {
            queues.withLock { queues in
                queues.removeAll { $0.queue == nil }
                queues.append(Connection(queue: queue))
            }
        }

        var open: [DatabaseQueue] { queues.withLock { $0.compactMap(\.queue) } }
    }

    static let signposter = OSSignposter(subsystem: "us.atlasapps.apps.tablet", category: "SQLiteCore")

    /// Opens `url` read-only. Cheap: reads the 100-byte header and the first page of the schema.
    ///
    /// For WAL databases inside the App Sandbox, grant access to the sidecars with
    /// ``RelatedItemAccess`` first.
    public init(url: URL, mode: OpenMode = .readOnly) throws {
        let state = Self.signposter.beginInterval("Open", "\(url.lastPathComponent, privacy: .public)")
        defer { Self.signposter.endInterval("Open", state) }

        self.url = url
        self.mode = mode
        self.header = try DatabaseFileHeader(contentsOf: url)

        var configuration = Configuration()
        configuration.readonly = true
        configuration.label = "SQLiteCore.\(url.lastPathComponent)"
        // Don't wait long for a writer in another process holding a lock.
        configuration.busyMode = .timeout(1)
        configuration.foreignKeysEnabled = false
        self.schemaCache = SchemaCache()
        self.connections = Connections()
        do {
            self.queue = try DatabaseQueue(path: Self.sqlitePath(for: url, mode: mode), configuration: configuration)
        } catch {
            throw SQLiteCoreError.normalize(error)
        }
        connections.add(queue)
    }

    private init(
        url: URL, mode: OpenMode, header: DatabaseFileHeader, queue: DatabaseQueue, schemaCache: SchemaCache, connections: Connections
    ) {
        self.url = url
        self.mode = mode
        self.header = header
        self.queue = queue
        self.schemaCache = schemaCache
        self.connections = connections
        connections.add(queue)
    }

    /// The filename handed to SQLite. Immutable mode needs a URI; the system SQLite is
    /// built with `SQLITE_USE_URI`, so `file:` names are honored without extra open flags.
    static func sqlitePath(for url: URL, mode: OpenMode) -> String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        switch mode {
        case .readOnly:
            return path
        case .immutable:
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "?#%;=&")
            let encoded = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
            return "file:\(encoded)?mode=ro&immutable=1"
        }
    }

    /// A second, independent read-only connection to the same file.
    public func makeBackgroundConnection() throws -> SQLiteDatabase {
        var configuration = queue.configuration
        configuration.label = (configuration.label ?? "SQLiteCore") + ".background"
        do {
            let queue = try DatabaseQueue(path: Self.sqlitePath(for: url, mode: mode), configuration: configuration)
            return SQLiteDatabase(url: url, mode: mode, header: header, queue: queue, schemaCache: schemaCache, connections: connections)
        } catch {
            throw SQLiteCoreError.normalize(error)
        }
    }

    /// Interrupts the statement currently running on this connection (`sqlite3_interrupt`).
    /// The interrupted call throws `CancellationError`, exactly as if the Swift task awaiting it
    /// had been cancelled. Prefer cancelling the task; use this to stop work you don't own.
    public func interrupt() {
        queue.interrupt()
    }

    /// Closes this connection and every other one to the file that came from it. Reading from them
    /// throws.
    ///
    /// Needed when the file was renamed, moved or deleted. Apple's SQLite notices, and from then on
    /// every connection fails with a disk I/O error. So does each new one, wherever the file is now,
    /// until all of those from before are closed.
    @concurrent
    public func closeAll() async {
        for queue in connections.open {
            queue.interrupt()
            try? queue.close()
        }
    }

    /// Runs `body` on the connection, translating GRDB errors into ``SQLiteCoreError``.
    func read<T: Sendable>(_ body: @Sendable (Database) throws -> T) async throws -> T {
        do {
            return try await queue.read(body)
        } catch {
            throw SQLiteCoreError.normalize(error)
        }
    }

    // MARK: Metadata

    public func info() async throws -> DatabaseInfo {
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        return try await read { db in
            DatabaseInfo(
                sqliteVersion: try String.fetchOne(db, sql: "SELECT sqlite_version()") ?? "?",
                journalMode: try String.fetchOne(db, sql: "PRAGMA journal_mode") ?? "?",
                pageSize: try Int.fetchOne(db, sql: "PRAGMA page_size") ?? 0,
                pageCount: try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0,
                freelistCount: try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0,
                encoding: try String.fetchOne(db, sql: "PRAGMA encoding") ?? "?",
                userVersion: try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0,
                applicationID: try Int.fetchOne(db, sql: "PRAGMA application_id") ?? 0,
                fileSize: fileSize
            )
        }
    }

    public func schema() async throws -> DatabaseSchema {
        let state = Self.signposter.beginInterval("Schema")
        defer { Self.signposter.endInterval("Schema", state) }
        return try await read { db in try SchemaIntrospection.listTables(db) }
    }

    public func describe(_ table: TableSummary) async throws -> TableDescription {
        try await read { db in try schemaCache.describe(db, table) }
    }

    /// Describes `tables` in one read, in order. Leaves out tables SQLite can't describe, such
    /// as those whose module is missing.
    public func describeEach(_ tables: [TableSummary]) async throws -> [TableDescription] {
        try await read { db in
            var descriptions: [TableDescription] = []
            descriptions.reserveCapacity(tables.count)
            for table in tables {
                try Task.checkCancellation()
                do {
                    try descriptions.append(schemaCache.describe(db, table))
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as DatabaseError where error.resultCode == .SQLITE_INTERRUPT {
                    throw error
                } catch {
                    continue
                }
            }
            return descriptions
        }
    }

    /// The table's definition, triggers and, when SQLite can read them, its columns, indexes and
    /// foreign keys. A table SQLite can't describe (a missing module, a view over a dropped
    /// table) still returns its `CREATE` statement, with the reason in
    /// ``TableStructure/unavailable``.
    public func structure(of table: TableSummary) async throws -> TableStructure {
        try await read { db in try SchemaIntrospection.structure(db, table, coreData: schemaCache.coreDataStore(db)) }
    }

    // MARK: Rows

    public func fetchPage(_ query: BrowseQuery, start: PageStart, limit: Int) async throws -> Page {
        let state = Self.signposter.beginInterval("Page", "\(query.table.name, privacy: .public)")
        defer { Self.signposter.endInterval("Page", state) }
        let pageQuery = query.page(start)
        let clock = ContinuousClock()
        let started = clock.now
        var page = try await read { db in
            var rows: [[Cell]] = []
            rows.reserveCapacity(limit)
            var keys: [[DatabaseValue]] = []
            keys.reserveCapacity(limit)
            var first: RowCursor?
            var last: RowCursor?
            for segment in pageQuery.segments {
                let remaining = limit - rows.count
                guard remaining > 0 else { break }
                var arguments = segment.arguments
                arguments += [remaining]
                if let offset = pageQuery.offset { arguments += [offset] }
                let cursor = try Row.fetchCursor(db, sql: segment.sql, arguments: arguments)
                while let row = try cursor.next() {
                    let rowCursor = query.decodeCursor(row)
                    if first == nil { first = rowCursor }
                    last = rowCursor
                    keys.append(query.decodeKey(row))
                    rows.append(query.decodeCells(row))
                }
            }
            if pageQuery.isReversed {
                rows.reverse()
                keys.reverse()
                swap(&first, &last)
            }
            return Page(
                rows: rows, rowKeys: keys, firstCursor: first, lastCursor: last, reachedEnd: rows.count < limit, elapsed: .zero
            )
        }
        page.elapsed = clock.now - started
        return page
    }

    /// Fetches the rows with `rowids`, returned in the order given. Rowids that no longer exist
    /// are skipped. Used for pages of a rowid snapshot (see ``TableBrowser``).
    func fetchRows(_ query: BrowseQuery, rowids: [Int64]) async throws -> Page {
        let state = Self.signposter.beginInterval("Page", "\(query.table.name, privacy: .public) snapshot")
        defer { Self.signposter.endInterval("Page", state) }
        guard let sql = query.rowsByRowidSQL(count: rowids.count) else {
            return Page(rows: [], rowKeys: [], firstCursor: nil, lastCursor: nil, reachedEnd: true, elapsed: .zero)
        }
        let clock = ContinuousClock()
        let started = clock.now
        var page = try await read { db in
            var byRowid: [Int64: (RowCursor?, [Cell])] = [:]
            byRowid.reserveCapacity(rowids.count)
            let cursor = try Row.fetchCursor(db, sql: sql, arguments: StatementArguments(rowids))
            while let row = try cursor.next() {
                let rowid: Int64 = row[0]
                byRowid[rowid] = (query.decodeCursor(row), query.decodeCells(row))
            }
            let ordered = rowids.compactMap { byRowid[$0] }
            return Page(
                rows: ordered.map(\.1), rowKeys: rowids.filter { byRowid[$0] != nil }.map { [$0.databaseValue] },
                firstCursor: ordered.first?.0, lastCursor: ordered.last?.0, reachedEnd: false, elapsed: .zero
            )
        }
        page.elapsed = clock.now - started
        return page
    }

    /// One row's cells, previewed like a page's (TEXT cut to ``BrowseQuery/textPreviewLength``
    /// characters, large BLOBs left out), or `nil` if the row is gone. A row found by key is
    /// returned even if it no longer matches the query's filters.
    public func fetchRow(_ query: BrowseQuery, at locator: RowLocator) async throws -> [Cell]? {
        switch locator {
        case .key(let key):
            guard let sql = query.rowByKeySQL(), key.count == query.rowKey.columns.count else { return nil }
            return try await read { db in
                try Row.fetchOne(db, sql: sql, arguments: StatementArguments(key)).map { query.decodeCells($0) }
            }
        case .position(let position):
            return try await fetchPage(query, start: .offset(position), limit: 1).rows.first
        }
    }

    /// One value, for inspecting a cell: in full, or its first `limit` characters (TEXT) or
    /// bytes (BLOB). The returned cell's `length` and `isTruncated` say what was left out.
    /// `nil` if the row is gone.
    public func fetchCell(_ query: BrowseQuery, column: String, at locator: RowLocator, limit: Int? = nil) async throws -> Cell? {
        guard let (sql, arguments) = query.cellSQL(column: column, at: locator, limit: limit) else { return nil }
        return try await read { db in
            guard let row = try Row.fetchOne(db, sql: sql, arguments: arguments) else { return nil }
            return Cell(value: row[0], length: row[1])
        }
    }

    // MARK: Counting

    /// A row count that never scans the table.
    ///
    /// Uses `sqlite_stat1` when `ANALYZE` has run, otherwise `max(rowid) - min(rowid) + 1`
    /// (two b-tree descents; exact for dense rowids, an overestimate when rows were deleted).
    public func estimatedRowCount(_ table: TableDescription) async throws -> RowCount {
        guard table.summary.kind != .query else { return .unknown }
        return try await estimate(table, includingRowidRange: false).rowCount
    }

    /// ``estimatedRowCount(_:)`` and ``rowidRange(_:)`` in one read, descending the rowid b-tree
    /// once for both.
    public func estimate(_ table: TableDescription) async throws -> (rowCount: RowCount, rowidRange: ClosedRange<Int64>?) {
        try await estimate(table, includingRowidRange: true)
    }

    private func estimate(
        _ table: TableDescription, includingRowidRange: Bool
    ) async throws -> (rowCount: RowCount, rowidRange: ClosedRange<Int64>?) {
        let pageCount = Int(header.isPageCountValid ? header.pageCount : 0)
        let pageSize = header.pageSize
        return try await read { db in
            guard table.summary.kind != .query else {
                return try (.unknown, includingRowidRange ? Self.rowidRange(db, table) : nil)
            }
            // Each stat1 row starts with the number of entries in the table or one of its
            // indexes; CAST keeps that leading integer.
            if try db.tableExists("sqlite_stat1", in: table.ref.schema),
                let n = try Int.fetchOne(
                    db,
                    sql: "SELECT max(CAST(stat AS INTEGER)) FROM \(table.ref.schema.sqlIdentifier).sqlite_stat1 WHERE tbl = ?",
                    arguments: [table.ref.name]
                )
            {
                return try (.estimated(n), includingRowidRange ? Self.rowidRange(db, table) : nil)
            }
            guard case .rowid = table.rowKey else { return (.unknown, nil) }
            guard let range = try Self.rowidRange(db, table) else { return (.exact(0), nil) }
            let (span, overflow) = range.upperBound.subtractingReportingOverflow(range.lowerBound)
            guard !overflow, span < Int64(Int.max) else { return (.unknown, range) }
            let estimate = Int(span) + 1
            if estimate == 1 { return (.exact(1), range) }
            // Sparse rowids (random keys) make the span meaningless. A row needs a few bytes
            // of a leaf page, which bounds how many rows the file can hold.
            if pageCount > 0, estimate > pageCount * (pageSize / 4) { return (.unknown, range) }
            return (.estimated(estimate), range)
        }
    }

    /// `min()` and `max()` in one SELECT defeat SQLite's min/max optimization and scan the
    /// whole table; as separate scalar subqueries each one is a single b-tree descent.
    static func rowidRangeSQL(rowid quotedRowid: String, table: TableRef) -> String {
        "SELECT (SELECT min(\(quotedRowid)) FROM \(table.quoted)), (SELECT max(\(quotedRowid)) FROM \(table.quoted))"
    }

    /// `min(rowid)...max(rowid)`, from two b-tree descents. `nil` for empty or rowid-less tables.
    public func rowidRange(_ table: TableDescription) async throws -> ClosedRange<Int64>? {
        try await read { db in try Self.rowidRange(db, table) }
    }

    private static func rowidRange(_ db: Database, _ table: TableDescription) throws -> ClosedRange<Int64>? {
        guard case .rowid(let rowid) = table.rowKey else { return nil }
        guard let row = try Row.fetchOne(db, sql: rowidRangeSQL(rowid: rowid.sqlIdentifier, table: table.ref)),
            let min: Int64 = row[0], let max: Int64 = row[1]
        else { return nil }
        return min...max
    }

    /// `SELECT count(*)`. Scans the table: run it on a background connection, and cancel the
    /// task (or call ``interrupt()``) to stop it.
    public func exactRowCount(_ table: TableRef) async throws -> Int {
        try await read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table.quoted)") ?? 0
        }
    }

    /// Streams the cursor of every `stride`-th row in browse order (rows 0, stride, 2·stride…)
    /// and finally the total row count. Feeds page anchors so any page can be fetched by
    /// keyset, and replaces the estimated row count with an exact one.
    ///
    /// The scan runs on a connection of its own, opened when it starts and closed when it ends
    /// or is cancelled. Reads on one connection run in order, and a scan can take seconds, so
    /// sharing a connection would hold up everything else on it.
    ///
    /// With `rowidLimit` above zero, a rowid table's scan also collects every rowid in browse
    /// order, as long as there are at most `rowidLimit` rows: a snapshot of the order that
    /// ``TableBrowser`` pages through with rowid lookups instead of re-sorting for each page.
    /// Batches arrive at least every `progressInterval` while rows stream, so callers can show
    /// progress even when a filter matches few rows.
    func scanAnchors(
        _ query: BrowseQuery,
        stride: Int,
        batch: Int = 256,
        rowidLimit: Int = 0,
        progressInterval: Duration = .milliseconds(100)
    ) -> AsyncThrowingStream<AnchorBatch, Error> {
        let collectsRowids: Bool = if case .rowid = query.rowKey, rowidLimit > 0 { true } else { false }
        return AsyncThrowingStream { continuation in
            let task = Task { [self] in
                let state = Self.signposter.beginInterval("AnchorScan", "\(query.table.name, privacy: .public)")
                defer { Self.signposter.endInterval("AnchorScan", state) }
                do {
                    let connection = try makeBackgroundConnection()
                    try await connection.queue.read { db in
                        let (sql, arguments) = query.cursorScan()
                        let cursor = try Row.fetchCursor(db, sql: sql, arguments: arguments)
                        let clock = ContinuousClock()
                        var lastYield = clock.now
                        var anchors: [RowCursor] = []
                        var rowids: [Int64] = []
                        var collecting = collectsRowids
                        if collecting { rowids.reserveCapacity(min(rowidLimit, 65_536)) }
                        var firstAnchorIndex = 0
                        var count = 0
                        func flush(isComplete: Bool) {
                            continuation.yield(
                                AnchorBatch(
                                    firstPage: firstAnchorIndex, anchors: anchors, rowids: rowids, rowsScanned: count, isComplete: isComplete
                                ))
                            firstAnchorIndex += anchors.count
                            anchors.removeAll(keepingCapacity: true)
                            rowids.removeAll(keepingCapacity: true)
                            lastYield = clock.now
                        }
                        while let row = try cursor.next() {
                            if count % stride == 0, let anchor = query.decodeCursor(row) {
                                anchors.append(anchor)
                            }
                            if collecting {
                                if count < rowidLimit {
                                    rowids.append(row[0])
                                } else {
                                    // Too many rows to keep: stop, and let the consumer drop what it has.
                                    collecting = false
                                    rowids.removeAll()
                                }
                            }
                            count += 1
                            if anchors.count == batch || (count & 255 == 0 && clock.now - lastYield >= progressInterval) {
                                flush(isComplete: false)
                            }
                        }
                        flush(isComplete: true)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: SQLiteCoreError.normalize(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

public struct AnchorBatch: Sendable {
    /// Page index of the first anchor in `anchors`.
    public var firstPage: Int
    public var anchors: [RowCursor]
    /// Rowids of the rows scanned since the previous batch, in browse order, when collecting.
    public var rowids: [Int64]
    /// Rows scanned so far (rows that matched the filters).
    public var rowsScanned: Int
    /// When true, `rowsScanned` is the exact row count.
    public var isComplete: Bool
}
