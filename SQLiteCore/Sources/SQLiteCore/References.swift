import Foundation
public import GRDB

/// A foreign key, in some table, that refers to another table: ``ForeignKeyInfo`` seen from the
/// table it refers to. `orders.customer_id REFERENCES customers` is an incoming key of `customers`.
public struct IncomingForeignKey: Sendable, Hashable, Identifiable {
    /// The table the key is declared in, whose rows refer to the other table's.
    public var table: TableRef
    public var key: ForeignKeyInfo

    public init(table: TableRef, key: ForeignKeyInfo) {
        self.table = table
        self.key = key
    }

    public var id: String { "\(table.name)#\(key.id)" }

    /// `orders.customer_id`, or `orders (isbn, printing)` for a key of several columns.
    public var name: String {
        key.originColumns.count == 1
            ? "\(table.name).\(key.originColumns[0])"
            : "\(table.name) (\(key.originColumns.joined(separator: ", ")))"
    }

    /// Filters on ``table`` that find the rows referring to one row of `destination`, the table the
    /// key refers to. `value` gives that row's value for a column of `destination` (spelled as
    /// `destination` spells it), in full. Each filter compares with the referenced column's
    /// collating sequence, as SQLite does when it checks the key: a key to a `NOCASE` column
    /// refers to `'ABC'` with `'abc'`.
    ///
    /// `nil` when a referenced value is NULL or missing (no row refers to a NULL), or the key's
    /// columns in `destination` can't be resolved.
    public func filters(referringTo value: (String) -> DatabaseValue?, in destination: TableDescription) -> [Filter]? {
        guard let columns = key.resolvedDestinationColumns(in: destination) else { return nil }
        let collations = destination.keyCollations(columns)
        var filters: [Filter] = []
        for (origin, (column, collation)) in zip(key.originColumns, zip(columns, collations)) {
            guard let value = value(column), !value.isNull, var filter = Filter(column: origin, equalTo: value) else { return nil }
            if let collation, collation.caseInsensitiveCompare("BINARY") != .orderedSame { filter.collation = collation }
            filters.append(filter)
        }
        return filters
    }
}

extension SQLiteDatabase {
    /// The foreign keys in the main schema's tables that refer to the table named `name`,
    /// including the table's own (a key to itself, such as `employees.manager_id`). Sorted by
    /// table, then by key.
    public func incomingForeignKeys(to name: String) async throws -> [IncomingForeignKey] {
        try await read { db in try SchemaIntrospection.incomingForeignKeys(db, to: name, coreData: schemaCache.coreDataStore(db)) }
    }

    /// How many of `query`'s rows match its filters, counting at most `limit`: a result of
    /// `limit` means "`limit` or more". The scan stops at `limit`, but finding few or no rows
    /// reads every row unless an index serves the filters.
    public func countRows(_ query: BrowseQuery, limit: Int) async throws -> Int {
        let (sql, arguments) = query.countSQL(limit: limit)
        return try await read { db in try Int.fetchOne(db, sql: sql, arguments: arguments) ?? 0 }
    }
}

extension SchemaIntrospection {
    static func incomingForeignKeys(_ db: Database, to name: String, coreData: CoreDataStore? = nil) throws -> [IncomingForeignKey] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT t.name AS source, f.id, f."table", f."from", f."to", f.on_update, f.on_delete
                FROM pragma_table_list AS t, pragma_foreign_key_list(t.name, t.schema) AS f
                WHERE t.schema = 'main' AND t.type = 'table' AND f."table" = ? COLLATE NOCASE
                ORDER BY t.name COLLATE NOCASE, f.id, f.seq
                """,
            arguments: [name]
        )
        var keys: [IncomingForeignKey] = []
        for row in rows {
            let source: String = row["source"]
            let id: Int = row["id"]
            if keys.last?.table.name != source || keys.last?.key.id != id {
                keys.append(
                    IncomingForeignKey(
                        table: TableRef(name: source),
                        key: ForeignKeyInfo(
                            id: id, destinationTable: row["table"], originColumns: [], destinationColumns: [],
                            onUpdate: row["on_update"], onDelete: row["on_delete"])
                    ))
            }
            keys[keys.count - 1].key.originColumns.append(row["from"])
            keys[keys.count - 1].key.destinationColumns.append(row["to"])
        }
        if let coreData {
            for (table, tableKeys) in coreData.foreignKeys {
                for key in tableKeys where key.destinationTable.isSameSQLName(as: name) {
                    keys.append(IncomingForeignKey(table: TableRef(name: table), key: key))
                }
            }
            keys.sort { ($0.table.name.lowercased(), $0.key.id) < ($1.table.name.lowercased(), $1.key.id) }
        }
        return keys
    }
}
