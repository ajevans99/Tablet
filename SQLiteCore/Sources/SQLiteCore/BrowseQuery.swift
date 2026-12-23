import Foundation
public import GRDB

public struct SortSpec: Sendable, Hashable, Codable {
    public var column: String
    public var ascending: Bool

    public init(column: String, ascending: Bool = true) {
        self.column = column
        self.ascending = ascending
    }
}

/// The position of one row in a browse order: its sort values (one per sort term) and its key.
/// Where to find one row again: by its key, or, for relations without one (views), by its
/// position in the query's order.
public enum RowLocator: Sendable, Hashable {
    /// The row's key values, in ``RowKey/columns`` order.
    case key([DatabaseValue])
    case position(Int)
}

public struct RowCursor: Sendable, Hashable {
    public var sortValues: [DatabaseValue]
    public var key: [DatabaseValue]

    public init(sortValues: [DatabaseValue] = [], key: [DatabaseValue]) {
        self.sortValues = sortValues
        self.key = key
    }
}

/// Where a page starts.
public enum PageStart: Sendable, Hashable {
    case first
    /// Rows strictly after the cursor (keyset paging forward).
    case after(RowCursor)
    /// Rows at or after the cursor (jumping to a known anchor).
    case atOrAfter(RowCursor)
    /// Rows strictly before the cursor (keyset paging backward).
    case before(RowCursor)
    /// `LIMIT/OFFSET` fallback for relations without a usable key, such as views.
    case offset(Int)
}

/// The statements that fetch one page. Segments run in order, each with `LIMIT` set to the rows
/// still missing, until the page is full. Splitting a keyset predicate into segments keeps each
/// one a single index range (see ``BrowseQuery``).
struct PageQuery: Sendable {
    struct Segment: Sendable {
        /// Ends with `LIMIT ?`; the executor binds the remaining row count (and the offset).
        var sql: String
        var arguments: StatementArguments
    }

    var segments: [Segment]
    var offset: Int?
    /// Backward pages are fetched in reverse order; callers must reverse the rows.
    var isReversed: Bool
}

/// Builds the SQL for browsing one table or view in pages.
///
/// - Identifiers are always quoted; values (filters, cursors, limits, offsets) are always bound.
/// - Tables are paged by keyset on the rowid or the `WITHOUT ROWID` primary key, so a page
///   deep in a table costs the same as the first one. Sorting adds the sort columns in front of
///   the key, with explicit `NULL` handling, because row-value comparisons treat `NULL` as
///   unknown and SQLite orders `NULL` before every other value.
/// - With one sort term, "rows after the cursor" is split into at most two segments that are each
///   one index range, `(s, key) > (?, ?)` and `s IS NULL` or `s IS NOT NULL`. A single `OR`
///   predicate makes SQLite scan the index from the start when sorting descending.
/// - Views have no key and fall back to `LIMIT/OFFSET`.
/// - The table itself is the `FROM` clause; only a query someone wrote is wrapped in a subquery
///   (see ``TableRef/subquery``). Filters are a `WHERE` predicate compiled from a ``QuerySpec``.
public struct BrowseQuery: Sendable, Hashable {
    public var table: TableRef
    public var columns: [String]
    public var rowKey: RowKey
    /// Sort terms, most significant first.
    public var sort: [SortSpec]
    /// Rows past this many are never shown.
    public var limit: Int?
    /// TEXT values longer than this (in characters) are fetched as a prefix.
    public var textPreviewLength: Int
    /// BLOB values larger than this (in bytes) are fetched as an empty BLOB plus their size.
    public var blobInlineLimit: Int
    /// The compiled filters.
    var predicate: SQLPredicate?

    public init(
        table: TableRef,
        columns: [String],
        rowKey: RowKey,
        sort: [SortSpec] = [],
        limit: Int? = nil,
        textPreviewLength: Int = 512,
        blobInlineLimit: Int = 64 * 1024
    ) {
        self.table = table
        self.columns = columns
        self.rowKey = rowKey
        self.sort = sort
        self.limit = limit
        self.textPreviewLength = textPreviewLength
        self.blobInlineLimit = blobInlineLimit
    }

    /// Every column of the table in its natural order, optionally sorted by one column.
    public init(_ description: TableDescription, sort: SortSpec? = nil) {
        self.init(
            table: description.ref,
            columns: description.browsableColumns.map(\.name),
            rowKey: description.rowKey,
            sort: sort.map { [$0] } ?? []
        )
    }

    /// Compiles `spec` against the table it names. Throws ``SQLiteCoreError/unknownColumn(_:)``
    /// when the spec names a column the table doesn't have.
    public init(_ description: TableDescription, spec: QuerySpec) throws(SQLiteCoreError) {
        let browsable = description.browsableColumns
        func resolve(_ name: String) throws(SQLiteCoreError) -> String {
            if let column = browsable.first(where: { $0.name == name }) { return column.name }
            if let column = browsable.first(where: { $0.name.lowercased() == name.lowercased() }) { return column.name }
            throw .unknownColumn(name)
        }
        var columns: [String] = []
        for name in spec.columns ?? browsable.map(\.name) {
            columns.append(try resolve(name))
        }
        var sort: [SortSpec] = []
        for term in spec.sort {
            sort.append(SortSpec(column: try resolve(term.column), ascending: term.ascending))
        }
        self.init(table: description.ref, columns: columns, rowKey: description.rowKey, sort: sort, limit: spec.limit.map { max(0, $0) })
        predicate = try FilterCompiler.predicate(for: spec.filters, columns: description.columns)
    }

    /// Whether pages can be addressed by cursor (as opposed to only by offset).
    public var supportsKeyset: Bool { rowKey != .none }

    /// Whether filters select a subset of the rows.
    public var isFiltered: Bool { predicate != nil }

    /// Whether rows come in the table's own rowid order, which pages and estimates cheaply.
    var isNaturalRowidOrder: Bool {
        guard sort.isEmpty, case .rowid = rowKey else { return false }
        return true
    }

    private var keyColumns: [String] { rowKey.columns }

    // MARK: SQL

    private func selectList(includeCells: Bool) -> String {
        var items = keyColumns.map(\.sqlIdentifier)
        items += sort.map(\.column.sqlIdentifier)
        if includeCells {
            for column in columns {
                let c = column.sqlIdentifier
                // `typeof()` and `length()` on a bare column don't load TEXT/BLOB payloads.
                items.append(
                    """
                    CASE typeof(\(c)) WHEN 'text' THEN substr(\(c), 1, \(textPreviewLength)) \
                    WHEN 'blob' THEN CASE WHEN length(\(c)) <= \(blobInlineLimit) THEN \(c) ELSE x'' END \
                    ELSE \(c) END
                    """)
                items.append("CASE WHEN typeof(\(c)) IN ('text', 'blob') THEN length(\(c)) END")
            }
        }
        // A view or table may have no key and no sort; `SELECT` needs at least one item.
        return items.isEmpty ? "1" : items.joined(separator: ", ")
    }

    /// The key's direction: the first sort term's, so a single-column sort can walk an index
    /// on that column (which also orders by rowid) in either direction.
    private var keyAscending: Bool { sort.first?.ascending ?? true }

    private func orderBy(reversed: Bool) -> String {
        var terms = sort.map { "\($0.column.sqlIdentifier) \($0.ascending != reversed ? "ASC" : "DESC")" }
        let key = keyAscending != reversed ? "ASC" : "DESC"
        terms += keyColumns.map { "\($0.sqlIdentifier) \(key)" }
        if keyColumns.isEmpty, !sort.isEmpty {
            // Without a key, ties would come back in whatever order each OFFSET query's sort
            // produced, so pages could repeat or skip rows. The other columns break ties; rows
            // still tied are identical, so their order can't show.
            let sorted = Set(sort.map(\.column))
            terms += columns.filter { !sorted.contains($0) }.map { "\($0.sqlIdentifier) \(key)" }
        }
        return terms.isEmpty ? "" : " ORDER BY " + terms.joined(separator: ", ")
    }

    /// `(k1, k2) > (?, ?)`, or with `<`, `>=`, `<=`.
    private func keyComparison(_ op: String, _ cursor: RowCursor) -> SQLPredicate {
        let keys = keyColumns.map(\.sqlIdentifier)
        let sql =
            keys.count == 1
            ? "\(keys[0]) \(op) ?"
            : "(\(keys.joined(separator: ", "))) \(op) (\(Array(repeating: "?", count: keys.count).joined(separator: ", ")))"
        return SQLPredicate(sql: sql, arguments: cursor.key)
    }

    /// Disjoint predicates that together select the rows after `cursor` in scan order, in the
    /// order they come. `reversed` scans backward.
    func segments(after cursor: RowCursor, reversed: Bool, inclusive: Bool) -> [SQLPredicate] {
        let keyAscending = self.keyAscending != reversed
        let keyOp = (keyAscending ? ">" : "<") + (inclusive ? "=" : "")
        let sortValues = cursor.sortValues + Array(repeating: DatabaseValue.null, count: max(0, sort.count - cursor.sortValues.count))
        switch sort.count {
        case 0:
            return [keyComparison(keyOp, cursor)]
        case 1:
            // The key runs in the sort's direction, so `(s, key)` is one ordered tuple.
            let s = sort[0].column.sqlIdentifier
            let value = sortValues[0]
            if value.isNull {
                let key = keyComparison(keyOp, cursor)
                let nulls = SQLPredicate(sql: "\(s) IS NULL AND \(key.sql)", arguments: key.arguments)
                // NULLs sort first: after them come all other values when ascending, nothing when descending.
                return keyAscending ? [nulls, SQLPredicate(sql: "\(s) IS NOT NULL", arguments: [])] : [nulls]
            }
            let columns = ([s] + keyColumns.map(\.sqlIdentifier)).joined(separator: ", ")
            let placeholders = Array(repeating: "?", count: 1 + keyColumns.count).joined(separator: ", ")
            let tuple = SQLPredicate(sql: "(\(columns)) \(keyOp) (\(placeholders))", arguments: [value] + cursor.key)
            return keyAscending ? [tuple] : [tuple, SQLPredicate(sql: "\(s) IS NULL", arguments: [])]
        default:
            return [nested(sortValues, from: 0, reversed: reversed, keyOp: keyOp, cursor: cursor)]
        }
    }

    /// One predicate for several sort terms: lexicographic order with SQLite's NULL placement.
    private func nested(_ values: [DatabaseValue], from index: Int, reversed: Bool, keyOp: String, cursor: RowCursor) -> SQLPredicate {
        guard index < sort.count else { return keyComparison(keyOp, cursor) }
        let s = sort[index].column.sqlIdentifier
        let ascending = sort[index].ascending != reversed
        let value = values[index]
        let rest = nested(values, from: index + 1, reversed: reversed, keyOp: keyOp, cursor: cursor)
        if value.isNull {
            if ascending {
                return SQLPredicate(sql: "(\(s) IS NOT NULL OR (\(s) IS NULL AND \(rest.sql)))", arguments: rest.arguments)
            }
            return SQLPredicate(sql: "(\(s) IS NULL AND \(rest.sql))", arguments: rest.arguments)
        }
        let op = ascending ? ">" : "<"
        var sql = "(\(s) \(op) ? OR (\(s) = ? AND \(rest.sql))"
        if !ascending { sql += " OR \(s) IS NULL" }
        sql += ")"
        return SQLPredicate(sql: sql, arguments: [value, value] + rest.arguments)
    }

    private func whereClause(_ extra: SQLPredicate?) -> (String, [DatabaseValue]) {
        switch (predicate, extra) {
        case (nil, nil): ("", [])
        case (let filter?, nil): (" WHERE \(filter.sql)", filter.arguments)
        case (nil, let extra?): (" WHERE \(extra.sql)", extra.arguments)
        case (let filter?, let extra?): (" WHERE (\(filter.sql)) AND \(extra.sql)", filter.arguments + extra.arguments)
        }
    }

    /// SQL for one page of at most `limit` rows.
    func page(_ start: PageStart) -> PageQuery {
        var reversed = false
        var offset: Int?
        var cursorSegments: [SQLPredicate?] = [nil]

        switch start {
        case .first:
            break
        case .offset(let n):
            offset = n
        case .after(let cursor), .atOrAfter(let cursor):
            guard supportsKeyset else { break }
            let inclusive = if case .atOrAfter = start { true } else { false }
            cursorSegments = segments(after: cursor, reversed: false, inclusive: inclusive)
        case .before(let cursor):
            guard supportsKeyset else { break }
            reversed = true
            cursorSegments = segments(after: cursor, reversed: true, inclusive: false)
        }

        let select = "SELECT \(selectList(includeCells: true)) FROM \(table.quoted)"
        let order = orderBy(reversed: reversed)
        let segments = cursorSegments.map { segment in
            let (whereSQL, arguments) = whereClause(segment)
            let limitSQL = offset == nil ? " LIMIT ?" : " LIMIT ? OFFSET ?"
            return PageQuery.Segment(sql: select + whereSQL + order + limitSQL, arguments: StatementArguments(arguments))
        }
        return PageQuery(segments: segments, offset: offset, isReversed: reversed)
    }

    /// SQL that fetches the rows with the given rowids, in no particular order. Only for tables
    /// paged by rowid; the rows already matched the filters when their rowids were collected.
    func rowsByRowidSQL(count: Int) -> String? {
        guard case .rowid(let name) = rowKey, count > 0 else { return nil }
        let placeholders = Array(repeating: "?", count: count).joined(separator: ",")
        return "SELECT \(selectList(includeCells: true)) FROM \(table.quoted) WHERE \(name.sqlIdentifier) IN (\(placeholders))"
    }

    /// SQL that walks every row's cursor in browse order, for building page anchors and an
    /// exact count in the background. Rowid order without filters reads the table b-tree
    /// directly (`NOT INDEXED`) instead of letting the planner sort a covering index.
    func cursorScan() -> (sql: String, arguments: StatementArguments) {
        var from = table.quoted
        if isNaturalRowidOrder, predicate == nil {
            from += " NOT INDEXED"
        }
        let (whereSQL, arguments) = whereClause(nil)
        var sql = "SELECT \(selectList(includeCells: false)) FROM \(from)\(whereSQL)\(orderBy(reversed: false))"
        var statementArguments = StatementArguments(arguments)
        if let limit {
            sql += " LIMIT ?"
            statementArguments += [limit]
        }
        return (sql, statementArguments)
    }

    // MARK: Whole values

    /// Every column in full, with no preview limits, for copying and exporting.
    private var valuesList: String {
        columns.isEmpty ? "1" : columns.map(\.sqlIdentifier).joined(separator: ", ")
    }

    /// Rows `offset..<offset + count` in browse order (or every row, when `range` is `nil`),
    /// honoring ``limit``.
    func valuesSQL(range: Range<Int>? = nil) -> (sql: String, arguments: StatementArguments) {
        let (whereSQL, filterArguments) = whereClause(nil)
        var sql = "SELECT \(valuesList) FROM \(table.quoted)\(whereSQL)\(orderBy(reversed: false))"
        var arguments = StatementArguments(filterArguments)
        var upperBound = limit
        if let range { upperBound = min(upperBound ?? range.upperBound, range.upperBound) }
        if let upperBound {
            let offset = range?.lowerBound ?? 0
            sql += " LIMIT ? OFFSET ?"
            arguments += [max(0, upperBound - offset), offset]
        }
        return (sql, arguments)
    }

    /// Counts the rows that match, stopping at `limit`, so a count of many rows ends early.
    func countSQL(limit: Int) -> (sql: String, arguments: StatementArguments) {
        let (whereSQL, filterArguments) = whereClause(nil)
        var arguments = StatementArguments(filterArguments)
        arguments += [max(0, limit)]
        return ("SELECT count(*) FROM (SELECT 1 FROM \(table.quoted)\(whereSQL) LIMIT ?)", arguments)
    }

    /// One column of the rows that match, the first `limit` of them (`-1` for all), in no
    /// particular order.
    func columnSQL(_ column: String, limit: Int) -> (sql: String, arguments: StatementArguments) {
        let (whereSQL, filterArguments) = whereClause(nil)
        var arguments = StatementArguments(filterArguments)
        arguments += [limit]
        return ("SELECT \(column.sqlIdentifier) FROM \(table.quoted)\(whereSQL) LIMIT ?", arguments)
    }

    /// One row in full, by key.
    func valuesByKeySQL() -> String? {
        guard !keyColumns.isEmpty else { return nil }
        let predicate = keyColumns.map { "\($0.sqlIdentifier) = ?" }.joined(separator: " AND ")
        return "SELECT \(valuesList) FROM \(table.quoted) WHERE \(predicate)"
    }

    // MARK: Decoding

    /// Number of leading result columns that make up the cursor.
    var cursorWidth: Int { keyColumns.count + sort.count }

    func decodeCursor(_ row: Row) -> RowCursor? {
        guard supportsKeyset else { return nil }
        let key = (0..<keyColumns.count).map { row[$0] as DatabaseValue }
        let sortValues = (keyColumns.count..<cursorWidth).map { row[$0] as DatabaseValue }
        return RowCursor(sortValues: sortValues, key: key)
    }

    func decodeKey(_ row: Row) -> [DatabaseValue] {
        (0..<keyColumns.count).map { row[$0] as DatabaseValue }
    }

    /// One row by key, with the same columns as a page.
    func rowByKeySQL() -> String? {
        guard !keyColumns.isEmpty else { return nil }
        let predicate = keyColumns.map { "\($0.sqlIdentifier) = ?" }.joined(separator: " AND ")
        return "SELECT \(selectList(includeCells: true)) FROM \(table.quoted) WHERE \(predicate)"
    }

    /// One value and its length, optionally cut to `limit` characters or bytes.
    func cellSQL(column: String, at locator: RowLocator, limit: Int?) -> (String, StatementArguments)? {
        let c = column.sqlIdentifier
        var arguments = StatementArguments()
        let value: String
        if let limit {
            value = "CASE WHEN typeof(\(c)) IN ('text', 'blob') THEN substr(\(c), 1, ?) ELSE \(c) END"
            arguments += [limit]
        } else {
            value = c
        }
        let select = "SELECT \(value), CASE WHEN typeof(\(c)) IN ('text', 'blob') THEN length(\(c)) END FROM \(table.quoted)"
        switch locator {
        case .key(let key):
            guard !keyColumns.isEmpty, key.count == keyColumns.count else { return nil }
            let predicate = keyColumns.map { "\($0.sqlIdentifier) = ?" }.joined(separator: " AND ")
            arguments += StatementArguments(key)
            return ("\(select) WHERE \(predicate)", arguments)
        case .position(let position):
            let (whereSQL, filterArguments) = whereClause(nil)
            arguments += StatementArguments(filterArguments)
            arguments += [position]
            return ("\(select)\(whereSQL)\(orderBy(reversed: false)) LIMIT 1 OFFSET ?", arguments)
        }
    }

    func decodeCells(_ row: Row) -> [Cell] {
        var cells: [Cell] = []
        cells.reserveCapacity(columns.count)
        var index = cursorWidth
        for _ in columns {
            let value: DatabaseValue = row[index]
            let length: Int? = row[index + 1]
            cells.append(Cell(value: value, length: length))
            index += 2
        }
        return cells
    }
}

extension TableDescription {
    /// The columns `SELECT *` returns: hidden columns of virtual tables are left out.
    public var browsableColumns: [ColumnInfo] { columns.filter { $0.hidden != 1 } }
}
