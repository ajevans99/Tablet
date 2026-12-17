public import GRDB
import Foundation

public struct SortSpec: Sendable, Hashable {
    public var column: String
    public var ascending: Bool

    public init(column: String, ascending: Bool = true) {
        self.column = column
        self.ascending = ascending
    }
}

/// The position of one row in a browse order: its sort value (when sorted) and its key.
public struct RowCursor: Sendable, Hashable {
    public var sortValue: DatabaseValue?
    public var key: [DatabaseValue]

    public init(sortValue: DatabaseValue? = nil, key: [DatabaseValue]) {
        self.sortValue = sortValue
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

public struct PageQuery: Sendable, Hashable {
    public var sql: String
    public var arguments: StatementArguments
    /// Backward pages are fetched in reverse order; callers must reverse the rows.
    public var isReversed: Bool
}

/// Builds the SQL for browsing one table or view in pages.
///
/// - Identifiers are always quoted; values (cursors, limits, offsets) are always bound.
/// - Tables are paged by keyset on the rowid or the `WITHOUT ROWID` primary key, so a page
///   deep in a table costs the same as the first one. Sorting by a column adds that column
///   in front of the key, with explicit `NULL` handling because SQL row-value comparisons
///   treat `NULL` as unknown.
/// - Views have no key and fall back to `LIMIT/OFFSET`.
/// - The table itself is the `FROM` clause: nothing is ever wrapped in a subquery.
public struct BrowseQuery: Sendable, Hashable {
    public var table: TableRef
    public var columns: [String]
    public var rowKey: RowKey
    public var sort: SortSpec?
    /// TEXT values longer than this (in characters) are fetched as a prefix.
    public var textPreviewLength: Int
    /// BLOB values larger than this (in bytes) are fetched as an empty BLOB plus their size.
    public var blobInlineLimit: Int

    public init(
        table: TableRef,
        columns: [String],
        rowKey: RowKey,
        sort: SortSpec? = nil,
        textPreviewLength: Int = 512,
        blobInlineLimit: Int = 64 * 1024
    ) {
        self.table = table
        self.columns = columns
        self.rowKey = rowKey
        self.sort = sort
        self.textPreviewLength = textPreviewLength
        self.blobInlineLimit = blobInlineLimit
    }

    public init(_ description: TableDescription, sort: SortSpec? = nil) {
        self.init(
            table: description.ref,
            // Hidden columns of virtual tables are not part of SELECT *.
            columns: description.columns.filter { $0.hidden != 1 }.map(\.name),
            rowKey: description.rowKey,
            sort: sort
        )
    }

    /// Whether pages can be addressed by cursor (as opposed to only by offset).
    public var supportsKeyset: Bool { rowKey != .none }

    private var keyColumns: [String] { rowKey.columns }

    // MARK: SQL

    private func selectList(includeCells: Bool) -> String {
        var items = keyColumns.map(\.sqlIdentifier)
        if let sort {
            items.append(sort.column.sqlIdentifier)
        }
        if includeCells {
            for column in columns {
                let c = column.sqlIdentifier
                // `typeof()` and `length()` on a bare column don't load TEXT/BLOB payloads.
                items.append("""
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

    private func orderBy(ascending: Bool) -> String {
        let direction = ascending ? "ASC" : "DESC"
        var terms: [String] = []
        if let sort {
            terms.append("\(sort.column.sqlIdentifier) \(direction)")
        }
        terms += keyColumns.map { "\($0.sqlIdentifier) \(direction)" }
        return terms.isEmpty ? "" : " ORDER BY " + terms.joined(separator: ", ")
    }

    /// The predicate selecting rows after `cursor` when scanning in `ascending` order.
    private func predicate(after cursor: RowCursor, ascending: Bool, inclusive: Bool) -> (String, StatementArguments) {
        let keys = keyColumns.map(\.sqlIdentifier)
        let op = (ascending ? ">" : "<") + (inclusive ? "=" : "")
        let keyTerm: String
        if keys.count == 1 {
            keyTerm = "\(keys[0]) \(op) ?"
        } else {
            let placeholders = Array(repeating: "?", count: keys.count).joined(separator: ", ")
            keyTerm = "(\(keys.joined(separator: ", "))) \(op) (\(placeholders))"
        }
        let keyArguments = StatementArguments(cursor.key)

        guard let sort else {
            return (keyTerm, keyArguments)
        }
        let s = sort.column.sqlIdentifier
        let sortValue = cursor.sortValue ?? .null
        // SQLite orders NULL before every other value: first when ascending, last when descending.
        if sortValue.isNull {
            if ascending {
                return ("((\(s) IS NULL AND \(keyTerm)) OR \(s) IS NOT NULL)", keyArguments)
            } else {
                return ("(\(s) IS NULL AND \(keyTerm))", keyArguments)
            }
        }
        let strict = ascending ? ">" : "<"
        var sql = "(\(s) \(strict) ? OR (\(s) = ? AND \(keyTerm))"
        if !ascending {
            sql += " OR \(s) IS NULL"
        }
        sql += ")"
        var arguments: StatementArguments = [sortValue, sortValue]
        arguments += keyArguments
        return (sql, arguments)
    }

    /// SQL for one page of at most `limit` rows.
    public func page(_ start: PageStart, limit: Int) -> PageQuery {
        let baseAscending = sort?.ascending ?? true
        var whereClause = ""
        var arguments: StatementArguments = []
        var ascending = baseAscending
        var isReversed = false
        var offset: Int?

        switch start {
        case .first:
            break
        case .offset(let n):
            offset = n
        case .after(let cursor), .atOrAfter(let cursor):
            guard supportsKeyset else { break }
            let inclusive = if case .atOrAfter = start { true } else { false }
            let (sql, args) = predicate(after: cursor, ascending: ascending, inclusive: inclusive)
            whereClause = " WHERE " + sql
            arguments += args
        case .before(let cursor):
            guard supportsKeyset else { break }
            ascending.toggle()
            isReversed = true
            let (sql, args) = predicate(after: cursor, ascending: ascending, inclusive: false)
            whereClause = " WHERE " + sql
            arguments += args
        }

        var sql = "SELECT \(selectList(includeCells: true)) FROM \(table.quoted)\(whereClause)\(orderBy(ascending: ascending)) LIMIT ?"
        arguments += [limit]
        if let offset {
            sql += " OFFSET ?"
            arguments += [offset]
        }
        return PageQuery(sql: sql, arguments: arguments, isReversed: isReversed)
    }

    /// SQL that walks every row's cursor in browse order, for building page anchors and an
    /// exact count in the background. Rowid order reads the table b-tree directly
    /// (`NOT INDEXED`) instead of letting the planner sort a covering index.
    public func cursorScan() -> String {
        var from = table.quoted
        if sort == nil, case .rowid = rowKey {
            from += " NOT INDEXED"
        }
        return "SELECT \(selectList(includeCells: false)) FROM \(from)\(orderBy(ascending: sort?.ascending ?? true))"
    }

    // MARK: Decoding

    /// Number of leading result columns that make up the cursor.
    var cursorWidth: Int { keyColumns.count + (sort == nil ? 0 : 1) }

    func decodeCursor(_ row: Row) -> RowCursor? {
        guard supportsKeyset else { return nil }
        let key = (0..<keyColumns.count).map { row[$0] as DatabaseValue }
        let sortValue: DatabaseValue? = sort == nil ? nil : row[keyColumns.count] as DatabaseValue
        return RowCursor(sortValue: sortValue, key: key)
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
