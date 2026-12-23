import Foundation
import GRDB
import SQLite3

/// A statement someone wrote, ready for the grid to page, sort and filter like a view.
public struct PreparedQuery: Sendable, Hashable {
    /// The rows as a relation: ``TableRef/subquery`` is the `SELECT` that produces them, columns
    /// are named as `SELECT *` names them (a repeated name gets a `:1` suffix), and columns read
    /// straight from a table keep that table's foreign keys.
    public var description: TableDescription
    /// The statement as written, without its `;`.
    public var statement: String
    /// The rows were read once and kept, because the statement can't be a subquery (`EXPLAIN`).
    public var isSnapshot: Bool
    /// A snapshot stopped at ``SQLiteDatabase/querySnapshotLimit`` rows.
    public var isTruncated: Bool
}

extension SQLiteDatabase {
    /// The most rows kept from a statement that can't be a subquery.
    public static let querySnapshotLimit = 10_000

    /// Checks one statement someone wrote and describes its rows, without reading them.
    ///
    /// Only statements that read and return rows run: `SELECT`, `WITH`, `VALUES`, `EXPLAIN`, and a
    /// `PRAGMA` that only reports (run as its table-valued function, such as `pragma_table_info`).
    /// Anything that would write throws ``SQLiteCoreError/notReadOnly(_:)``; the connection is
    /// read-only anyway. `name` titles the result, for example in an export's file name.
    public func describeQuery(_ sql: String, name: String) async throws -> PreparedQuery {
        let statements = SQLScript.statements(in: sql)
        guard let range = statements.first else { throw SQLiteCoreError.emptyQuery }
        guard statements.count == 1 else { throw SQLiteCoreError.multipleStatements }
        let statement = String(sql[range])
        return try await read { db in try QueryIntrospection.prepare(db, statement: statement, name: name, coreData: coreData.store(db)) }
    }
}

enum QueryIntrospection {
    static func prepare(_ db: Database, statement text: String, name: String, coreData: CoreDataStore? = nil) throws -> PreparedQuery {
        let keyword = SQLScript.firstKeyword(of: text) ?? ""
        var source = text
        var pragma: String?
        if keyword == "PRAGMA" {
            let rewritten = try pragmaSelect(text)
            pragma = rewritten.name
            source = rewritten.sql
        }
        let statement: Statement
        do {
            statement = try db.makeStatement(sql: source)
        } catch let error as DatabaseError {
            guard let pragma else { throw error }
            let message = error.message ?? ""
            let reason =
                message.hasPrefix("no such table: pragma_")
                ? "only pragmas that report something, such as table_info or index_list, can run here."
                : message + "."
            throw SQLiteCoreError.pragmaUnavailable(name: pragma, reason: reason)
        }
        guard statement.isReadonly else { throw SQLiteCoreError.notReadOnly(keyword.isEmpty ? "this" : keyword) }
        guard statement.columnCount > 0 else { throw SQLiteCoreError.noRows(keyword.isEmpty ? "This statement" : keyword) }

        var isSnapshot = false
        var isTruncated = false
        var outer = keyword == "EXPLAIN" ? nil : try? db.makeStatement(sql: "SELECT * FROM \(wrapped(source))")
        if outer == nil {
            (source, isTruncated) = try snapshot(statement, limit: SQLiteDatabase.querySnapshotLimit)
            isSnapshot = true
            outer = try db.makeStatement(sql: "SELECT * FROM \(wrapped(source))")
        }
        guard let outer else { throw SQLiteCoreError.noRows(keyword) }

        let names = outer.columnNames
        let handle = outer.sqliteStatement
        func string(_ pointer: UnsafePointer<CChar>?) -> String? { pointer.map { String(cString: $0) } }
        let columns = names.indices.map { index in
            ColumnInfo(
                name: names[index],
                declaredType: string(sqlite3_column_decltype(handle, Int32(index))) ?? "",
                isNotNull: false, defaultValueSQL: nil, primaryKeyPosition: 0, hidden: 0
            )
        }
        let origins = names.indices.map { index -> ColumnOrigin? in
            guard let schema = string(sqlite3_column_database_name(handle, Int32(index))),
                let table = string(sqlite3_column_table_name(handle, Int32(index))),
                let column = string(sqlite3_column_origin_name(handle, Int32(index)))
            else { return nil }
            return ColumnOrigin(table: TableRef(schema: schema, name: table), column: column)
        }
        let summary = TableSummary(
            ref: TableRef(name: name, subquery: source), kind: .query, columnCount: columns.count,
            isWithoutRowID: false, isStrict: false
        )
        let description = TableDescription(
            summary: summary,
            columns: columns,
            foreignKeys: try foreignKeys(db, names: names, origins: origins, coreData: coreData),
            indexes: [],
            sql: text,
            rowKey: .none
        )
        return PreparedQuery(description: description, statement: text, isSnapshot: isSnapshot, isTruncated: isTruncated)
    }

    private static func wrapped(_ sql: String) -> String {
        TableRef(name: "", subquery: sql).quoted
    }

    /// Where a result column's values come from, when it names a table's column directly.
    struct ColumnOrigin: Hashable {
        var table: TableRef
        var column: String
    }

    /// The foreign keys of the tables result columns come from, renamed to the result's
    /// columns. A key counts only when each of its columns is in the result exactly once, so
    /// a self-join, which reads the same column twice, links neither copy.
    static func foreignKeys(_ db: Database, names: [String], origins: [ColumnOrigin?], coreData: CoreDataStore? = nil) throws -> [ForeignKeyInfo] {
        var result: [ForeignKeyInfo] = []
        let tables = Set(origins.compactMap { $0?.table }).sorted { $0.description < $1.description }
        for table in tables {
            for key in try SchemaIntrospection.foreignKeys(db, table, coreData: coreData) {
                var columns: [String] = []
                for column in key.originColumns {
                    let matches = origins.indices.filter {
                        origins[$0]?.table == table && origins[$0]?.column.caseInsensitiveCompare(column) == .orderedSame
                    }
                    guard matches.count == 1 else { break }
                    columns.append(names[matches[0]])
                }
                guard columns.count == key.originColumns.count else { continue }
                var renamed = key
                renamed.id = result.count
                renamed.originColumns = columns
                result.append(renamed)
            }
        }
        return result
    }

    /// `PRAGMA [schema.]name[(argument)]` as `SELECT * FROM pragma_name(argument)`: the
    /// table-valued form exists only for pragmas that report something without side effects.
    static func pragmaSelect(_ text: String) throws -> (name: String, sql: String) {
        let plain = SQLScript.removingComments(from: text).trimmingCharacters(in: .whitespacesAndNewlines)
        // PRAGMA [schema.]name [= value | (argument)], each name bare or quoted.
        let pattern =
            #/(?i)PRAGMA\s+(?:("(?:[^"]|"")*"|\[[^\]]*\]|`(?:[^`]|``)*`|[A-Za-z_][A-Za-z0-9_$]*)\s*\.\s*)?("(?:[^"]|"")*"|\[[^\]]*\]|`(?:[^`]|``)*`|[A-Za-z_][A-Za-z0-9_$]*)\s*(?:(=).*|\((.*)\))?\s*/#
        let guess = plain.dropFirst(6).trimmingCharacters(in: .whitespaces).prefix { $0.isLetter || $0 == "_" }
        guard let match = plain.wholeMatch(of: pattern.dotMatchesNewlines()) else {
            throw SQLiteCoreError.pragmaUnavailable(name: String(guess), reason: "Tablet couldn’t read its name and argument.")
        }
        let name = unquoted(String(match.output.2))
        guard match.output.3 == nil else {
            throw SQLiteCoreError.pragmaUnavailable(name: name, reason: "it changes a setting.")
        }
        guard name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
            throw SQLiteCoreError.pragmaUnavailable(name: name, reason: "there’s no pragma by that name.")
        }
        var function = "pragma_\(name)"
        if let schema = match.output.1.map({ unquoted(String($0)) }), schema.lowercased() != "main" {
            function = "\(schema.sqlIdentifier).\(function)"
        }
        var arguments = ""
        if let argument = match.output.4?.trimmingCharacters(in: .whitespaces), !argument.isEmpty {
            arguments = "(\(literal(argument)))"
        }
        return (name, "SELECT * FROM \(function)\(arguments)")
    }

    /// A pragma's argument as a value: numbers and strings as written, names as strings.
    private static func literal(_ argument: String) -> String {
        if argument.hasPrefix("'") || Double(argument) != nil { return argument }
        return "'" + unquoted(argument).replacing("'", with: "''") + "'"
    }

    private static func unquoted(_ identifier: String) -> String {
        guard let first = identifier.first, let last = identifier.last, identifier.count >= 2 else { return identifier }
        switch (first, last) {
        case ("\"", "\""): return String(identifier.dropFirst().dropLast()).replacing("\"\"", with: "\"")
        case ("`", "`"): return String(identifier.dropFirst().dropLast()).replacing("``", with: "`")
        case ("[", "]"): return String(identifier.dropFirst().dropLast())
        default: return identifier
        }
    }

    /// Runs `statement` and keeps up to `limit` rows as a `SELECT` over `VALUES`, so they can be
    /// paged, sorted and filtered like any query's.
    static func snapshot(_ statement: Statement, limit: Int) throws -> (sql: String, truncated: Bool) {
        let names = statement.columnNames
        var rows: [String] = []
        var truncated = false
        let cursor = try Row.fetchCursor(statement)
        while let row = try cursor.next() {
            guard rows.count < limit else {
                truncated = true
                break
            }
            rows.append("(" + (0..<row.count).map { literal(row[$0] as DatabaseValue) }.joined(separator: ", ") + ")")
        }
        guard !rows.isEmpty else {
            return ("SELECT " + names.map { "NULL AS \($0.sqlIdentifier)" }.joined(separator: ", ") + " WHERE 0", truncated)
        }
        let columns = names.enumerated().map { "column\($0.offset + 1) AS \($0.element.sqlIdentifier)" }
        return ("SELECT \(columns.joined(separator: ", ")) FROM (VALUES\n\(rows.joined(separator: ",\n")))", truncated)
    }

    /// `value` as an SQL literal that reads back as the same value and storage class.
    static func literal(_ value: DatabaseValue) -> String {
        switch value.storage {
        case .null:
            return "NULL"
        case .int64(let int):
            return String(int)
        case .double(let double):
            if double.isNaN { return "NULL" }
            if double.isInfinite { return double < 0 ? "-1e999" : "1e999" }
            let text = String(double)
            return text.contains(where: { $0 == "." || $0 == "e" }) ? text : text + ".0"
        case .string(let string):
            return "'" + string.replacing("'", with: "''") + "'"
        case .blob(let data):
            return "X'" + data.map { String(format: "%02X", $0) }.joined() + "'"
        }
    }
}
