public import Foundation
import GRDB

/// Compares two databases, schema and rows: what a migration changed, say. The database
/// "before" is opened read-only with the one "after" attached to the same connection, so
/// comparing rows is a join SQLite runs, not a copy of either table.
///
/// Rows are matched by the table's primary key, or by rowid when the key isn't the same on both
/// sides. A row is changed when any column both sides have holds a different value or the same
/// value stored differently (`1` and `'1'`, `1` and `1.0`), compared byte for byte whatever the
/// column's collation.
public final class DatabaseComparison: Sendable {
    public let before: SQLiteDatabase
    public let afterURL: URL
    public let afterMode: OpenMode

    /// The schema name the "after" database is attached as.
    static let afterSchema = "after"

    /// Opens `before` and attaches `after`. A WAL database "after" whose sidecars can't be opened
    /// is attached `immutable` instead, like the app opens one; ``afterMode`` says which.
    public init(before: URL, beforeMode: OpenMode = .readOnly, after: URL, afterMode: OpenMode = .readOnly) async throws {
        let database = try SQLiteDatabase(url: before, mode: beforeMode)
        let header = try DatabaseFileHeader(contentsOf: after)
        var mode = afterMode
        do {
            try await database.attach(after, mode: mode, as: Self.afterSchema)
        } catch let error as SQLiteCoreError where mode == .readOnly && header.isWAL && error.isSidecarFailure {
            mode = .immutable
            try await database.attach(after, mode: mode, as: Self.afterSchema)
        }
        self.before = database
        self.afterURL = after
        self.afterMode = mode
    }

    // MARK: Schema

    public func schema() async throws -> SchemaComparison {
        try await before.read { db in
            let beforeObjects = try Self.objects(db, schema: "main")
            let afterObjects = try Self.objects(db, schema: Self.afterSchema)
            var objects: [SchemaComparison.Object] = []
            for (key, old) in beforeObjects {
                guard let new = afterObjects[key] else {
                    objects.append(
                        .init(type: old.type, name: old.name, table: old.table, change: .removed, beforeSQL: old.sql, isVirtual: old.isVirtual))
                    continue
                }
                var object = SchemaComparison.Object(
                    type: new.type, name: new.name, table: new.table, change: .unchanged, beforeSQL: old.sql, afterSQL: new.sql,
                    isVirtual: old.isVirtual || new.isVirtual)
                if Self.normalized(old.sql) != Self.normalized(new.sql) {
                    object.change = .changed
                    if old.type == "table", !object.isVirtual {
                        object.columns = try Self.columnChanges(db, before: old.name, after: new.name)
                    }
                }
                objects.append(object)
            }
            for (key, new) in afterObjects where beforeObjects[key] == nil {
                objects.append(
                    .init(type: new.type, name: new.name, table: new.table, change: .added, afterSQL: new.sql, isVirtual: new.isVirtual))
            }
            objects.sort { a, b in
                let (ra, rb) = (SchemaComparison.typeOrder(a.type), SchemaComparison.typeOrder(b.type))
                if ra != rb { return ra < rb }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            return SchemaComparison(
                objects: objects,
                beforeUserVersion: try Int.fetchOne(db, sql: "PRAGMA main.user_version") ?? 0,
                afterUserVersion: try Int.fetchOne(db, sql: "PRAGMA \(Self.afterSchema.sqlIdentifier).user_version") ?? 0
            )
        }
    }

    private struct SchemaObject {
        var type: String
        var name: String
        var table: String
        var sql: String?
        var isVirtual = false
    }

    /// The tables, views, indexes and triggers in `schema`, by type and SQLite's folded name.
    /// SQLite's own objects, the indexes it makes for constraints and virtual tables' shadow
    /// tables are left out: they change only when what they belong to does.
    private static func objects(_ db: Database, schema: String) throws -> [String: SchemaObject] {
        let kinds = try Row.fetchAll(
            db, sql: "SELECT name, type FROM pragma_table_list WHERE schema = ? AND type IN ('shadow', 'virtual')", arguments: [schema])
        let shadow = Set(kinds.filter { $0["type"] == "shadow" }.map { $0["name"] as String })
        let virtual = Set(kinds.filter { $0["type"] == "virtual" }.map { $0["name"] as String })
        var objects: [String: SchemaObject] = [:]
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT type, name, tbl_name, sql FROM \(schema.sqlIdentifier).sqlite_schema
                WHERE name NOT LIKE 'sqlite\\_%' ESCAPE '\\' AND sql IS NOT NULL
                """)
        for row in rows {
            let name: String = row["name"]
            guard !shadow.contains(name) else { continue }
            let object = SchemaObject(
                type: row["type"], name: name, table: row["tbl_name"], sql: row["sql"], isVirtual: virtual.contains(name))
            objects["\(object.type) \(name.sqliteFolded)"] = object
        }
        return objects
    }

    /// `sql` with runs of whitespace made one space, so reindenting isn't a change.
    static func normalized(_ sql: String?) -> String? {
        sql?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func columnChanges(_ db: Database, before: String, after: String) throws -> [SchemaComparison.ColumnChange] {
        func columns(_ table: String, _ schema: String) throws -> [ColumnInfo] {
            try Row.fetchAll(
                db, sql: "SELECT name, type, \"notnull\", dflt_value, pk, hidden FROM pragma_table_xinfo(?, ?) ORDER BY cid",
                arguments: [table, schema]
            ).map { row in
                ColumnInfo(
                    name: row["name"], declaredType: row["type"] ?? "", isNotNull: row["notnull"], defaultValueSQL: row["dflt_value"],
                    primaryKeyPosition: row["pk"], hidden: row["hidden"])
            }
        }
        let old = try columns(before, "main")
        let new = try columns(after, afterSchema)
        var changes: [SchemaComparison.ColumnChange] = []
        for column in old {
            if let match = new.first(where: { $0.name.sqliteFolded == column.name.sqliteFolded }) {
                if match.declaredType != column.declaredType || match.isNotNull != column.isNotNull
                    || match.defaultValueSQL != column.defaultValueSQL || match.primaryKeyPosition != column.primaryKeyPosition
                    || match.hidden != column.hidden
                {
                    changes.append(.init(name: match.name, change: .changed, before: column, after: match))
                }
            } else {
                changes.append(.init(name: column.name, change: .removed, before: column))
            }
        }
        for column in new where !old.contains(where: { $0.name.sqliteFolded == column.name.sqliteFolded }) {
            changes.append(.init(name: column.name, change: .added, after: column))
        }
        return changes
    }

    // MARK: Rows

    /// Compares the rows of `table`, which must be an ordinary table on both sides, listing up to
    /// `limit` rows of each kind of difference in key order. Scans both tables: cancel the task
    /// to stop it.
    public func rows(of table: String, limit: Int = 100, textLength: Int = 200) async throws -> RowComparison {
        try await before.read { db in
            func describe(_ schema: String) throws -> TableDescription {
                let summary = try SchemaIntrospection.listTables(db, schema: schema).tables
                    .first { $0.name.sqliteFolded == table.sqliteFolded && $0.kind == .table }
                guard let summary else { throw SQLiteCoreError.unknownTable(table) }
                return try SchemaIntrospection.describe(db, summary)
            }
            let old = try describe("main")
            let new = try describe(Self.afterSchema)
            let byPrimaryKey = try Self.primaryKeyMatchesOneToOne(db, before: old, after: new)
            let plan = RowComparisonPlan(before: old, after: new, byPrimaryKey: byPrimaryKey, textLength: textLength)
            var comparison = RowComparison(
                table: new.ref.name, key: plan.keyTitles, columns: plan.columns.map(\.after),
                onlyBefore: plan.onlyBefore, onlyAfter: plan.onlyAfter,
                beforeCount: try Int.fetchOne(db, sql: "SELECT count(*) FROM \(old.ref.quoted)") ?? 0,
                afterCount: try Int.fetchOne(db, sql: "SELECT count(*) FROM \(new.ref.quoted)") ?? 0
            )
            guard plan.canMatchRows else {
                comparison.unavailable = .noCommonKey
                return comparison
            }
            let width = plan.columns.count
            let keyWidth = plan.keyTitles.count
            func cells(_ row: Row, from start: Int, count: Int) -> [Cell] {
                (0..<count).map { i in Cell(value: row[start + 2 * i], length: row[start + 2 * i + 1]) }
            }
            // Listing stops at `limit`; only then is a second pass needed to count the rest.
            func list(_ difference: RowComparisonPlan.Difference) throws -> (rows: [Row], count: Int) {
                let rows = try Row.fetchAll(db, sql: plan.rowsSQL(difference), arguments: [limit])
                guard rows.count >= limit else { return (rows, rows.count) }
                return (rows, try Int.fetchOne(db, sql: plan.countSQL(difference)) ?? 0)
            }
            let removed = try list(.removed)
            comparison.removed = removed.count
            comparison.removedRows = removed.rows.map { row in
                .init(key: cells(row, from: 0, count: keyWidth), before: cells(row, from: 2 * keyWidth, count: width))
            }
            let added = try list(.added)
            comparison.added = added.count
            comparison.addedRows = added.rows.map { row in
                .init(key: cells(row, from: 0, count: keyWidth), after: cells(row, from: 2 * keyWidth, count: width))
            }
            let changed = try list(.changed)
            comparison.changed = changed.count
            let flags = 2 * keyWidth + 4 * width
            let afterKey = flags + width
            let keyFlags = afterKey + 2 * keyWidth
            comparison.changedRows = changed.rows.map { row in
                var difference = RowComparison.Difference(
                    key: cells(row, from: 0, count: keyWidth),
                    before: cells(row, from: 2 * keyWidth, count: width),
                    after: cells(row, from: 2 * keyWidth + 2 * width, count: width),
                    changedColumns: (0..<width).filter { (row[flags + $0] as Bool?) == true }
                )
                if plan.comparesKey {
                    difference.changedKeyColumns = (0..<keyWidth).filter { (row[keyFlags + $0] as Bool?) == true }
                    if !difference.changedKeyColumns.isEmpty { difference.afterKey = cells(row, from: afterKey, count: keyWidth) }
                }
                return difference
            }
            return comparison
        }
    }
}

extension DatabaseComparison {
    /// The declared primary key's columns, in key order.
    static func primaryKey(_ table: TableDescription) -> [String] {
        table.columns.filter { $0.primaryKeyPosition > 0 }.sorted { $0.primaryKeyPosition < $1.primaryKeyPosition }.map(\.name)
    }

    /// Whether rows can be matched by the primary key one to one: both sides declare the same
    /// key with the same collations, and neither holds a NULL in it. A rowid table's key can
    /// (SQLite allows it for compatibility), and NULLs would all match one another. A key whose
    /// collation changed matches differently on each side.
    static func primaryKeyMatchesOneToOne(_ db: Database, before: TableDescription, after: TableDescription) throws -> Bool {
        let oldKey = primaryKey(before)
        let newKey = primaryKey(after)
        guard !oldKey.isEmpty, oldKey.map(\.sqliteFolded) == newKey.map(\.sqliteFolded) else { return false }
        guard try keyCollations(db, before, schema: "main") == keyCollations(db, after, schema: afterSchema) else { return false }
        return try !hasNullKeys(db, before) && !hasNullKeys(db, after)
    }

    /// The collation of each primary key column, from the index SQLite keeps for the key. An
    /// `INTEGER PRIMARY KEY` is the rowid, which has no such index and compares as a number.
    private static func keyCollations(_ db: Database, _ table: TableDescription, schema: String) throws -> [String] {
        let index = try String.fetchOne(
            db, sql: "SELECT name FROM pragma_index_list(?, ?) WHERE origin = 'pk'", arguments: [table.ref.name, schema])
        guard let index else { return primaryKey(table).map { _ in "BINARY" } }
        return try String.fetchAll(
            db, sql: "SELECT coll FROM pragma_index_xinfo(?, ?) WHERE key = 1 ORDER BY seqno", arguments: [index, schema]
        ).map { $0.uppercased() }
    }

    private static func hasNullKeys(_ db: Database, _ table: TableDescription) throws -> Bool {
        guard case .rowid = table.rowKey, table.rowIDAliasColumn == nil else { return false }
        let nullable = table.columns.filter { $0.primaryKeyPosition > 0 && !$0.isNotNull }
        guard !nullable.isEmpty else { return false }
        let condition = nullable.map { "\($0.name.sqlIdentifier) IS NULL" }.joined(separator: " OR ")
        return try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM \(table.ref.quoted) WHERE \(condition))") ?? false
    }
}

extension SQLiteDatabase {
    /// Attaches the database at `url` as `name`. Outside a transaction, which `ATTACH` can't run
    /// in; the connection stays read-only, so the attached file is read-only too.
    func attach(_ url: URL, mode: OpenMode, as name: String) async throws {
        let path = Self.sqlitePath(for: url, mode: mode)
        do {
            try await queue.writeWithoutTransaction { db in
                try db.execute(sql: "ATTACH DATABASE ? AS \(name.sqlIdentifier)", arguments: [path])
                // ATTACH opens the file lazily; reading the schema surfaces a missing sidecar now.
                _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM \(name.sqlIdentifier).sqlite_schema")
            }
        } catch {
            try? await queue.writeWithoutTransaction { db in try db.execute(sql: "DETACH DATABASE \(name.sqlIdentifier)") }
            throw SQLiteCoreError.normalize(error)
        }
    }
}

/// The SQL that compares one table's rows: how rows are matched, which columns are compared, and
/// the statements that count and list each kind of difference.
struct RowComparisonPlan {
    enum Difference { case removed, added, changed }

    struct Column {
        var before: String
        var after: String
    }

    /// Key expressions on each side: the primary key's columns, or each side's rowid name.
    var beforeKey: [String] = []
    var afterKey: [String] = []
    var keyTitles: [String] = []
    /// Columns both sides have, outside the key, in the "before" table's order.
    var columns: [Column] = []
    var onlyBefore: [String] = []
    var onlyAfter: [String] = []
    let before: TableRef
    let after: TableRef
    let textLength: Int
    /// Bytes of a BLOB kept: enough to tell UUIDs and short keys apart.
    static let blobPrefix = 16

    var canMatchRows: Bool { !beforeKey.isEmpty }
    /// Whether the key's own values are compared too: a primary key matched under its collation
    /// (`NOCASE`) can match a value stored differently. A rowid can't.
    private(set) var comparesKey = false

    /// - Parameter byPrimaryKey: Match by the primary key, which must be the same on both sides
    ///   and unique on each (see ``DatabaseComparison/primaryKeyMatchesOneToOne(_:before:after:)``);
    ///   otherwise by rowid when both are rowid tables.
    init(before old: TableDescription, after new: TableDescription, byPrimaryKey: Bool, textLength: Int) {
        before = old.ref
        after = new.ref
        self.textLength = textLength
        if byPrimaryKey {
            let newKey = DatabaseComparison.primaryKey(new)
            (beforeKey, afterKey, keyTitles) = (DatabaseComparison.primaryKey(old), newKey, newKey)
            comparesKey = true
        } else if case .rowid(let oldRowid) = old.rowKey, case .rowid(let newRowid) = new.rowKey {
            (beforeKey, afterKey, keyTitles) = ([oldRowid], [newRowid], ["rowid"])
        }
        let keyNames = Set(beforeKey.map(\.sqliteFolded))
        let newColumns = new.columns.filter { $0.hidden != 1 }
        for column in old.columns where column.hidden != 1 {
            if let match = newColumns.first(where: { $0.name.sqliteFolded == column.name.sqliteFolded }) {
                if !keyNames.contains(column.name.sqliteFolded) { columns.append(Column(before: column.name, after: match.name)) }
            } else {
                onlyBefore.append(column.name)
            }
        }
        onlyAfter = newColumns.filter { column in !old.columns.contains { $0.name.sqliteFolded == column.name.sqliteFolded } }.map(\.name)
    }

    private var keyMatch: String {
        zip(beforeKey, afterKey).map { "n.\($1.sqlIdentifier) IS o.\($0.sqlIdentifier)" }.joined(separator: " AND ")
    }

    /// Whether column `i` differs: a different value byte for byte, or the same one stored as
    /// another type.
    private func differs(_ column: Column) -> String {
        let (o, n) = ("o.\(column.before.sqlIdentifier)", "n.\(column.after.sqlIdentifier)")
        return "(\(o) IS NOT \(n) COLLATE BINARY OR typeof(\(o)) <> typeof(\(n)))"
    }

    private var keyColumns: [Column] {
        comparesKey ? zip(beforeKey, afterKey).map { Column(before: $0, after: $1) } : []
    }

    private var anyDiffers: String {
        let terms = (columns + keyColumns).map(differs)
        return terms.isEmpty ? "0" : terms.joined(separator: " OR ")
    }

    private func from(_ difference: Difference) -> String {
        switch difference {
        case .removed:
            "FROM \(before.quoted) AS o WHERE NOT EXISTS (SELECT 1 FROM \(after.quoted) AS n WHERE \(keyMatch))"
        case .added:
            "FROM \(after.quoted) AS n WHERE NOT EXISTS (SELECT 1 FROM \(before.quoted) AS o WHERE \(keyMatch))"
        case .changed:
            "FROM \(before.quoted) AS o JOIN \(after.quoted) AS n ON \(keyMatch) WHERE \(anyDiffers)"
        }
    }

    func countSQL(_ difference: Difference) -> String {
        "SELECT count(*) \(from(difference))"
    }

    /// Key cells, then the cells of ``columns``, each a preview and its full length. Changed rows
    /// have both sides' cells, then a flag per column saying whether it differs, then, when
    /// ``comparesKey``, the "after" key's cells and a flag per key column.
    func rowsSQL(_ difference: Difference) -> String {
        let alias = difference == .added ? "n" : "o"
        let key = (difference == .added ? afterKey : beforeKey).map { "\(alias).\($0.sqlIdentifier)" }
        var items = key.flatMap(preview)
        switch difference {
        case .removed: items += columns.flatMap { preview("o.\($0.before.sqlIdentifier)") }
        case .added: items += columns.flatMap { preview("n.\($0.after.sqlIdentifier)") }
        case .changed:
            items += columns.flatMap { preview("o.\($0.before.sqlIdentifier)") }
            items += columns.flatMap { preview("n.\($0.after.sqlIdentifier)") }
            items += columns.map(differs)
            items += keyColumns.flatMap { preview("n.\($0.after.sqlIdentifier)") }
            items += keyColumns.map(differs)
        }
        return "SELECT \(items.joined(separator: ", ")) \(from(difference)) ORDER BY \(key.joined(separator: ", ")) LIMIT ?"
    }

    /// A value cut to its first characters or, for a BLOB, bytes, and its full length.
    private func preview(_ expression: String) -> [String] {
        [
            "CASE typeof(\(expression)) WHEN 'text' THEN substr(\(expression), 1, \(textLength)) WHEN 'blob' THEN substr(\(expression), 1, \(Self.blobPrefix)) ELSE \(expression) END",
            "CASE WHEN typeof(\(expression)) IN ('text', 'blob') THEN length(\(expression)) END",
        ]
    }
}

// MARK: - Results

public struct SchemaComparison: Sendable, Hashable {
    public struct Object: Sendable, Hashable, Identifiable {
        public enum Change: Sendable, Hashable { case added, removed, changed, unchanged }

        /// `table`, `view`, `index` or `trigger`.
        public var type: String
        public var name: String
        /// The table an index or trigger belongs to; the object itself for a table or view.
        public var table: String
        public var change: Change
        public var beforeSQL: String?
        public var afterSQL: String?
        /// For a changed table, its columns that were added, removed or redefined.
        public var columns: [ColumnChange] = []
        /// A virtual table (FTS, R*Tree) on either side, whose rows aren't compared.
        public var isVirtual = false

        public var id: String { "\(type) \(name.sqliteFolded)" }
    }

    public struct ColumnChange: Sendable, Hashable {
        public enum Change: Sendable, Hashable { case added, removed, changed }
        public var name: String
        public var change: Change
        public var before: ColumnInfo?
        public var after: ColumnInfo?
    }

    /// Every table, view, index and trigger on either side, tables first, then by name.
    public var objects: [Object]
    public var beforeUserVersion: Int
    public var afterUserVersion: Int

    public var changes: [Object] { objects.filter { $0.change != .unchanged } }

    static func typeOrder(_ type: String) -> Int {
        ["table": 0, "view": 1, "index": 2, "trigger": 3][type] ?? 4
    }
}

public struct RowComparison: Sendable, Hashable {
    public enum Unavailable: Sendable, Hashable {
        /// The primary key differs between the sides (its columns or their collations), or holds
        /// NULLs, and one side has no rowid to match by instead.
        case noCommonKey
    }

    public struct Difference: Sendable, Hashable {
        /// The key's values: the primary key's columns, or the rowid.
        public var key: [Cell]
        /// The values of ``RowComparison/columns``, on each side the row exists on. TEXT is cut
        /// to its first characters and BLOBs to their first bytes, with their full lengths kept.
        public var before: [Cell]?
        public var after: [Cell]?
        /// For a changed row, the indexes in ``RowComparison/columns`` that differ.
        public var changedColumns: [Int] = []
        /// For a changed row whose key matched under its collation (`NOCASE`) but is stored
        /// differently, the indexes in ``RowComparison/key`` that differ, and the "after" key.
        public var changedKeyColumns: [Int] = []
        public var afterKey: [Cell]?
    }

    public var table: String
    /// The key's columns, or `rowid`.
    public var key: [String]
    /// The columns compared: those both sides have, outside the key.
    public var columns: [String]
    /// Columns only one side has, which aren't compared.
    public var onlyBefore: [String]
    public var onlyAfter: [String]
    public var beforeCount: Int
    public var afterCount: Int
    public var removed = 0
    public var added = 0
    public var changed = 0
    public var removedRows: [Difference] = []
    public var addedRows: [Difference] = []
    public var changedRows: [Difference] = []
    public var unavailable: Unavailable?

    public var unchanged: Int { beforeCount - removed - changed }
    public var isIdentical: Bool { unavailable == nil && removed == 0 && added == 0 && changed == 0 }
}
