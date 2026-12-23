import Foundation
import GRDB

/// SQLite column affinity, derived from a declared type with SQLite's rules
/// (<https://www.sqlite.org/datatype3.html#determination_of_column_affinity>).
public enum Affinity: String, Sendable, Hashable, CaseIterable {
    case integer = "INTEGER"
    case text = "TEXT"
    case blob = "BLOB"
    case real = "REAL"
    case numeric = "NUMERIC"

    public init(declaredType: String) {
        let type = declaredType.uppercased()
        if type.contains("INT") {
            self = .integer
        } else if type.contains("CHAR") || type.contains("CLOB") || type.contains("TEXT") {
            self = .text
        } else if type.contains("BLOB") || type.trimmingCharacters(in: .whitespaces).isEmpty {
            self = .blob
        } else if type.contains("REAL") || type.contains("FLOA") || type.contains("DOUB") {
            self = .real
        } else {
            self = .numeric
        }
    }
}

/// A hint for presenting a column, based on its declared type. SQLite does not enforce
/// these; cells always render from their actual storage class.
public enum ColumnPresentation: Sendable, Hashable {
    case integer, real, numeric, text, blob, boolean, date
    /// Declared `JSON`: SQLite gives it NUMERIC affinity, but it holds JSON text.
    case json
    case any

    public init(declaredType: String) {
        let type = declaredType.uppercased()
        if type.contains("BOOL") {
            self = .boolean
        } else if type.contains("DATE") || type.contains("TIME") {
            self = .date
        } else if type.contains("JSON") {
            self = .json
        } else if type.trimmingCharacters(in: .whitespaces).isEmpty || type == "ANY" {
            self = .any
        } else {
            switch Affinity(declaredType: type) {
            case .integer: self = .integer
            case .real: self = .real
            case .numeric: self = .numeric
            case .text: self = .text
            case .blob: self = .blob
            }
        }
    }
}

public struct TableRef: Sendable, Hashable, Codable, CustomStringConvertible {
    public var schema: String
    public var name: String
    /// For a query someone wrote (see ``SQLiteDatabase/describeQuery(_:name:)``), the `SELECT`
    /// whose rows stand in for a table's. `name` is then only the query's title.
    public var subquery: String?

    public init(schema: String = "main", name: String, subquery: String? = nil) {
        self.schema = schema
        self.name = name
        self.subquery = subquery
    }

    /// `"schema"."name"`, or a query's `SELECT` in parentheses, safe to interpolate into SQL as
    /// a `FROM` clause. The newline keeps a trailing `--` comment from swallowing the `)`.
    public var quoted: String {
        if let subquery { return "(\n\(subquery)\n)" }
        return "\(schema.sqlIdentifier).\(name.sqlIdentifier)"
    }

    public var description: String { subquery == nil ? "\(schema).\(name)" : "query:\(name)" }
}

/// One entry of `PRAGMA table_list`: enough to populate a sidebar without describing columns.
public struct TableSummary: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        case table, view, virtual, shadow
        /// The rows of a statement someone wrote; never in a ``DatabaseSchema``.
        case query
    }

    public var ref: TableRef
    public var kind: Kind
    public var columnCount: Int
    public var isWithoutRowID: Bool
    public var isStrict: Bool

    public var id: String { ref.description }
    public var name: String { ref.name }
    public var isSystem: Bool { kind == .shadow || ref.name.hasPrefix("sqlite_") }
}

public struct ColumnInfo: Sendable, Hashable, Identifiable {
    public var name: String
    public var declaredType: String
    public var isNotNull: Bool
    public var defaultValueSQL: String?
    /// 1-based position in the primary key, or 0.
    public var primaryKeyPosition: Int
    /// 0 for normal columns; 1 hidden (virtual tables), 2 virtual generated, 3 stored generated.
    public var hidden: Int

    public var id: String { name }
    public var affinity: Affinity { Affinity(declaredType: declaredType) }
    public var presentation: ColumnPresentation { ColumnPresentation(declaredType: declaredType) }
    public var isGenerated: Bool { hidden == 2 || hidden == 3 }
}

public struct ForeignKeyInfo: Sendable, Hashable, Identifiable {
    public var id: Int
    public var destinationTable: String
    public var originColumns: [String]
    /// Empty entries mean "the destination's primary key".
    public var destinationColumns: [String?]
    public var onUpdate: String
    public var onDelete: String
    /// A relationship of a Core Data store's model, which SQLite doesn't know about; see
    /// ``CoreDataStore``.
    public var isFromCoreDataModel = false
}

public struct IndexInfo: Sendable, Hashable, Identifiable {
    public var name: String
    public var columns: [String]
    /// The collating sequence of each of ``columns``, such as `BINARY` or `NOCASE`.
    public var collations: [String] = []
    public var isUnique: Bool
    /// `c` (CREATE INDEX), `u` (UNIQUE constraint) or `pk` (PRIMARY KEY).
    public var origin: String
    public var isPartial: Bool
    /// The `CREATE INDEX` statement; `nil` for indexes SQLite made for a constraint.
    public var sql: String?
    public var id: String { name }
}

public struct TriggerInfo: Sendable, Hashable, Identifiable {
    public var name: String
    /// The `CREATE TRIGGER` statement.
    public var sql: String
    public var id: String { name }
}

/// What a table's Structure tab shows. Unlike ``TableDescription`` it can be read for any table,
/// including virtual tables whose module macOS's SQLite doesn't include.
public struct TableStructure: Sendable, Hashable {
    public var summary: TableSummary
    /// The `CREATE` statement stored in `sqlite_schema`; `nil` for SQLite's own tables.
    public var sql: String?
    /// Columns, indexes and foreign keys, or `nil` when SQLite can't describe the table.
    public var table: TableDescription?
    /// Why ``table`` is `nil`, for example ``SQLiteCoreError/missingModule(_:)``.
    public var unavailable: SQLiteCoreError?
    public var triggers: [TriggerInfo]
    /// The foreign keys that refer to this table, for a table in the main schema.
    public var referencedBy: [IncomingForeignKey] = []

    /// For a virtual table, the module named after `USING`, such as `fts5` or `vec0`.
    public var module: String? {
        guard summary.kind == .virtual, let sql else { return nil }
        return sql.firstMatch(of: /(?i)\bUSING\s+["`\[]?(\w+)/).map { String($0.1) }
    }
}

/// How rows of a table can be addressed stably, which decides the paging strategy.
public enum RowKey: Sendable, Hashable {
    /// Rowid table. The payload is the name that reaches the rowid (`rowid`, `_rowid_` or
    /// `oid`): a table may declare a real column called `rowid` that shadows it.
    case rowid(String)
    /// `WITHOUT ROWID` table, keyed by its primary key columns.
    case primaryKey([String])
    /// Views and tables whose rowid is unreachable: only `LIMIT/OFFSET` paging works.
    case none

    public var columns: [String] {
        switch self {
        case .rowid(let name): [name]
        case .primaryKey(let columns): columns
        case .none: []
        }
    }
}

public struct TableDescription: Sendable, Hashable {
    public var summary: TableSummary
    public var columns: [ColumnInfo]
    public var foreignKeys: [ForeignKeyInfo]
    public var indexes: [IndexInfo]
    public var sql: String?
    public var rowKey: RowKey

    public var ref: TableRef { summary.ref }
    /// The `INTEGER PRIMARY KEY` column that aliases the rowid, if any.
    public var rowIDAliasColumn: String? {
        guard case .rowid = rowKey else { return nil }
        let pk = columns.filter { $0.primaryKeyPosition > 0 }
        guard pk.count == 1, pk[0].declaredType.uppercased() == "INTEGER" else { return nil }
        return pk[0].name
    }

    /// Whether `column` is the leading column of some index, so sorting by it is cheap.
    public func isIndexedLeading(_ column: String) -> Bool {
        if rowIDAliasColumn == column { return true }
        return indexes.contains { !$0.isPartial && $0.columns.first == column }
    }

    /// Whether an index can find the rows where `column` equals a value compared with
    /// `collation` (`nil` for the column's own): one that leads with the column, in that
    /// collation. Column names match case-insensitively, as in SQL.
    public func canLookUp(_ column: String, collation: String? = nil) -> Bool {
        if let alias = rowIDAliasColumn, alias.isSameSQLName(as: column) { return true }
        return indexes.contains { index in
            guard !index.isPartial, let first = index.columns.first, first.isSameSQLName(as: column) else { return false }
            return collation.map { $0.isSameSQLName(as: index.collations.first ?? "BINARY") } ?? true
        }
    }

    /// The collating sequence SQLite uses to match a foreign key to `columns` of this table: that
    /// of the unique index on exactly those columns (which SQLite requires the parent key to
    /// have), or `nil` (`BINARY`) for the rowid.
    func keyCollations(_ columns: [String]) -> [String?] {
        let wanted = Set(columns.map(\.sqliteFolded))
        guard
            let index = indexes.first(where: {
                $0.isUnique && !$0.isPartial && $0.columns.count == columns.count && Set($0.columns.map(\.sqliteFolded)) == wanted
            })
        else { return columns.map { _ in nil } }
        return columns.map { column in
            index.columns.firstIndex { $0.isSameSQLName(as: column) }.flatMap {
                $0 < index.collations.count ? index.collations[$0] : nil
            }
        }
    }
}

public struct DatabaseSchema: Sendable, Hashable {
    public var tables: [TableSummary]
    public var views: [TableSummary]
    public var system: [TableSummary]

    public var all: [TableSummary] { tables + views + system }
}

enum SchemaIntrospection {
    static func listTables(_ db: Database, schema: String = "main") throws -> DatabaseSchema {
        let rows = try Row.fetchAll(
            db,
            sql: "SELECT name, type, ncol, wr, strict FROM pragma_table_list WHERE schema = ? ORDER BY name COLLATE NOCASE",
            arguments: [schema]
        )
        var tables: [TableSummary] = []
        var views: [TableSummary] = []
        var system: [TableSummary] = []
        for row in rows {
            let name: String = row["name"]
            let kind = TableSummary.Kind(rawValue: row["type"]) ?? .table
            let summary = TableSummary(
                ref: TableRef(schema: schema, name: name),
                kind: kind,
                columnCount: row["ncol"],
                isWithoutRowID: row["wr"],
                isStrict: row["strict"]
            )
            if summary.isSystem {
                system.append(summary)
            } else if kind == .view {
                views.append(summary)
            } else {
                tables.append(summary)
            }
        }
        return DatabaseSchema(tables: tables, views: views, system: system)
    }

    static func describe(_ db: Database, _ summary: TableSummary, coreData: CoreDataStore? = nil) throws -> TableDescription {
        let ref = summary.ref
        let columns = try Row.fetchAll(
            db,
            sql: "SELECT name, type, \"notnull\", dflt_value, pk, hidden FROM pragma_table_xinfo(?, ?) ORDER BY cid",
            arguments: [ref.name, ref.schema]
        ).map { row in
            ColumnInfo(
                name: row["name"],
                declaredType: row["type"] ?? "",
                isNotNull: row["notnull"],
                defaultValueSQL: row["dflt_value"],
                primaryKeyPosition: row["pk"],
                hidden: row["hidden"]
            )
        }
        guard !columns.isEmpty else { throw SQLiteCoreError.unknownTable(ref.name) }

        var foreignKeys: [ForeignKeyInfo] = []
        if summary.kind == .table {
            foreignKeys = try Self.foreignKeys(db, ref, coreData: coreData)
        }

        var indexes: [IndexInfo] = []
        if summary.kind == .table {
            for row in try Row.fetchAll(
                db,
                sql: "SELECT name, \"unique\", origin, partial FROM pragma_index_list(?, ?)",
                arguments: [ref.name, ref.schema]
            ) {
                let name: String = row["name"]
                let keys = try Row.fetchAll(
                    db,
                    sql: "SELECT name, coll FROM pragma_index_xinfo(?, ?) WHERE key ORDER BY seqno",
                    arguments: [name, ref.schema]
                )
                indexes.append(
                    IndexInfo(
                        name: name, columns: keys.map { $0["name"] ?? "<expression>" }, collations: keys.map { $0["coll"] ?? "BINARY" },
                        isUnique: row["unique"], origin: row["origin"], isPartial: row["partial"], sql: nil
                    ))
            }
            indexes.sort { $0.name < $1.name }
        }

        if !indexes.isEmpty {
            let statements = try Row.fetchAll(
                db,
                sql: "SELECT name, sql FROM \(ref.schema.sqlIdentifier).sqlite_schema WHERE type = 'index' AND tbl_name = ?",
                arguments: [ref.name]
            ).reduce(into: [String: String]()) { $0[$1["name"]] = $1["sql"] }
            for i in indexes.indices { indexes[i].sql = statements[indexes[i].name] }
        }

        let sql = try createStatement(db, ref)

        return TableDescription(
            summary: summary,
            columns: columns,
            foreignKeys: foreignKeys,
            indexes: indexes,
            sql: sql,
            rowKey: rowKey(for: summary, columns: columns)
        )
    }

    /// A table's foreign keys, in `PRAGMA foreign_key_list` order.
    static func foreignKeys(_ db: Database, _ ref: TableRef, coreData: CoreDataStore? = nil) throws -> [ForeignKeyInfo] {
        var foreignKeys: [Int: ForeignKeyInfo] = [:]
        for row in try Row.fetchAll(
            db,
            sql: "SELECT id, \"table\", \"from\", \"to\", on_update, on_delete FROM pragma_foreign_key_list(?, ?) ORDER BY id, seq",
            arguments: [ref.name, ref.schema]
        ) {
            let id: Int = row["id"]
            var fk =
                foreignKeys[id]
                ?? ForeignKeyInfo(
                    id: id, destinationTable: row["table"], originColumns: [], destinationColumns: [],
                    onUpdate: row["on_update"], onDelete: row["on_delete"]
                )
            fk.originColumns.append(row["from"])
            fk.destinationColumns.append(row["to"])
            foreignKeys[id] = fk
        }
        var keys = foreignKeys.values.sorted { $0.id < $1.id }
        if ref.schema == "main", ref.subquery == nil, let table = coreData?.table(named: ref.name) {
            keys += coreData?.foreignKeys[table.name] ?? []
        }
        return keys
    }

    static func createStatement(_ db: Database, _ ref: TableRef) throws -> String? {
        try String.fetchOne(
            db,
            sql: "SELECT sql FROM \(ref.schema.sqlIdentifier).sqlite_schema WHERE name = ? AND type IN ('table', 'view')",
            arguments: [ref.name]
        )
    }

    static func structure(_ db: Database, _ summary: TableSummary, coreData: CoreDataStore? = nil) throws -> TableStructure {
        let ref = summary.ref
        let triggers = try Row.fetchAll(
            db,
            sql: """
                SELECT name, sql FROM \(ref.schema.sqlIdentifier).sqlite_schema
                WHERE type = 'trigger' AND tbl_name = ? AND sql IS NOT NULL ORDER BY name
                """,
            arguments: [ref.name]
        ).map { TriggerInfo(name: $0["name"], sql: $0["sql"]) }
        var structure = TableStructure(
            summary: summary, sql: try createStatement(db, ref), table: nil, unavailable: nil, triggers: triggers
        )
        do {
            structure.table = try describe(db, summary, coreData: coreData)
        } catch {
            guard let failure = SQLiteCoreError.normalize(error) as? SQLiteCoreError else { throw error }
            structure.unavailable = failure
        }
        if summary.kind == .table, ref.schema == "main" {
            structure.referencedBy = try incomingForeignKeys(db, to: ref.name, coreData: coreData)
        }
        return structure
    }

    static func rowKey(for summary: TableSummary, columns: [ColumnInfo]) -> RowKey {
        switch summary.kind {
        case .view, .query:
            return .none
        case .table, .shadow, .virtual:
            if summary.isWithoutRowID {
                let pk = columns.filter { $0.primaryKeyPosition > 0 }
                    .sorted { $0.primaryKeyPosition < $1.primaryKeyPosition }
                    .map(\.name)
                return pk.isEmpty ? .none : .primaryKey(pk)
            }
            if summary.kind == .virtual {
                // Virtual tables may or may not expose a rowid (FTS5 does; others vary).
                return .none
            }
            // A declared column can shadow each rowid alias; pick the first one that is free.
            let names = Set(columns.map { $0.name.lowercased() })
            if let alias = ["rowid", "_rowid_", "oid"].first(where: { !names.contains($0) }) {
                return .rowid(alias)
            }
            // All three names are shadowed; an INTEGER PRIMARY KEY still aliases the rowid.
            let pk = columns.filter { $0.primaryKeyPosition > 0 }
            if pk.count == 1, pk[0].declaredType.uppercased() == "INTEGER" {
                return .rowid(pk[0].name)
            }
            return .none
        }
    }
}
