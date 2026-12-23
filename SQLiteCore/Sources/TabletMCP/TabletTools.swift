import Foundation
import GRDB
import MCP
import SQLiteCore

extension TabletMCPError: LocalizedError {
    public var errorDescription: String? { message }
}

/// The tools Tablet serves: reading the databases open in its windows, and showing things there.
///
/// Every tool reads on a connection of its own, made for the call and closed after it, so a
/// slow query never holds up a window. The connections are read-only, like every connection
/// Tablet opens, and `run_query` only runs statements that read.
struct TabletTools {
    var host: any TabletMCPHost
    /// How long `run_query` and `get_selection` may read before they're interrupted.
    var timeout: Duration = .seconds(30)

    static let defaultRowLimit = 100
    static let maxRowLimit = 1_000
    static let maxSelectedRows = 50
    /// Rows stop being added to a result once its values reach about this many bytes.
    static let resultBudget = 512 * 1024

    func register(on server: Server) async {
        let host = host
        let timeout = timeout
        await server.addTool(Self.listDatabases, arguments: NoArguments.self) { _, _ in
            try await TabletTools(host: host, timeout: timeout).listDatabases()
        }
        await server.addTool(Self.listTables, arguments: ListTablesArguments.self) { arguments, _ in
            try await TabletTools(host: host, timeout: timeout).listTables(arguments)
        }
        await server.addTool(Self.describeTable, arguments: DescribeTableArguments.self) { arguments, _ in
            try await TabletTools(host: host, timeout: timeout).describeTable(arguments)
        }
        await server.addTool(Self.runQuery, arguments: RunQueryArguments.self) { arguments, _ in
            try await TabletTools(host: host, timeout: timeout).runQuery(arguments)
        }
        await server.addTool(Self.getSelection, arguments: NoArguments.self) { _, _ in
            try await TabletTools(host: host, timeout: timeout).getSelection()
        }
        await server.addTool(Self.showInTablet, arguments: ShowArguments.self) { arguments, _ in
            try await TabletTools(host: host, timeout: timeout).show(arguments)
        }
    }

    // MARK: Definitions

    static let databaseProperty: Value = [
        "type": "string",
        "description":
            "A database open in Tablet: its path, file name, or file name without extension, as list_databases shows. Defaults to the frontmost window’s database.",
    ]

    static let listDatabases = Tool(
        name: "list_databases",
        description:
            "Lists the SQLite databases open in Tablet’s windows, frontmost first. Only these databases can be read: Tablet can’t open other files on its own.",
        inputSchema: ["type": "object", "properties": [:]],
        annotations: [.title("List open databases"), .readOnly, .openWorld(false)]
    )

    static let listTables = Tool(
        name: "list_tables",
        description:
            "Lists a database’s tables and views with their column counts and approximate row counts. In a Core Data or SwiftData store, `core_data` names the entity (or many-to-many relationship) a table holds.",
        inputSchema: [
            "type": "object",
            "properties": [
                "database": databaseProperty,
                "include_system": ["type": "boolean", "description": "Also list sqlite_ tables and the shadow tables of virtual tables."],
            ],
        ],
        annotations: [.title("List tables"), .readOnly, .openWorld(false)]
    )

    static let describeTable = Tool(
        name: "describe_table",
        description:
            "Describes a table or view: its columns and types, primary key, foreign keys, the foreign keys in other tables that refer to it (referenced_by), indexes, triggers, the SQL that created it, and an approximate row count. In a Core Data or SwiftData store it also gives the entity, each column’s attribute or relationship name and role, and the relationships as foreign keys (from_core_data_model); Core Data dates are seconds since 2001-01-01, so use datetime(col + 978307200, 'unixepoch') to read them.",
        inputSchema: [
            "type": "object",
            "properties": [
                "database": databaseProperty,
                "table": ["type": "string", "description": "The table or view name."],
            ],
            "required": ["table"],
        ],
        annotations: [.title("Describe table"), .readOnly, .openWorld(false)]
    )

    static let runQuery = Tool(
        name: "run_query",
        description: """
            Runs one SQLite statement that reads (SELECT, WITH, VALUES, EXPLAIN, or a PRAGMA that reports, such as PRAGMA table_info(t)) and returns its first rows. Statements that would write are refused: the database is open read-only. Rows are arrays in the order of `columns`. TEXT longer than \(CellJSON.maxTextLength) characters comes back as {"text": prefix, "length": n}; a BLOB as {"blob_bytes": n}, with "base64" when it’s at most \(CellJSON.maxInlineBlobBytes) bytes. `truncated` is true when the statement had more rows than were returned. Stops after 30 seconds.
            """,
        inputSchema: [
            "type": "object",
            "properties": [
                "database": databaseProperty,
                "sql": ["type": "string", "description": "One statement; a trailing semicolon is fine."],
                "limit": [
                    "type": "integer", "minimum": 1, "maximum": .int(maxRowLimit),
                    "description": .string("The most rows to return. Defaults to \(defaultRowLimit)."),
                ],
            ],
            "required": ["sql"],
        ],
        annotations: [.title("Run read-only query"), .readOnly, .openWorld(false)]
    )

    static let getSelection = Tool(
        name: "get_selection",
        description:
            "Returns what the user is looking at in Tablet’s frontmost window: the table or query, its sort and filters, the focused cell, and the selected rows’ values (the first \(maxSelectedRows)). Use it when the user refers to “this row”, “the selected rows”, or “this table”.",
        inputSchema: ["type": "object", "properties": [:]],
        annotations: [.title("Get selection"), .readOnly, .openWorld(false)]
    )

    static let showInTablet = Tool(
        name: "show_in_tablet",
        description:
            "Shows something in a database’s Tablet window and brings it forward: a table or view, optionally filtered, or a query, which opens as a new query tab and runs. Pass either `table` or `sql`. Use it to point the user at rows, not to read them.",
        inputSchema: [
            "type": "object",
            "properties": [
                "database": databaseProperty,
                "table": ["type": "string", "description": "A table or view to show."],
                "filter": [
                    "type": "string",
                    "description":
                        "With `table`: what to type in the filter field. A comparison filters one column (`amount > 10`, `name = Ada`, `note is null`, `title contains swift`); other text shows rows where any column contains it.",
                ],
                "sql": ["type": "string", "description": "A read-only statement to open in a new query tab and run."],
            ],
        ],
        annotations: [.title("Show in Tablet"), .readOnly(false), .destructive(false), .idempotent(true), .openWorld(false)]
    )

    // MARK: Tools

    func listDatabases() async throws -> CallTool.Result {
        var databases: [Value] = []
        for open in await host.openDatabases() {
            var entry: [String: Value] = [
                "name": .string(open.name),
                "path": .string(open.url.path),
                "frontmost": .bool(open.isFrontmost),
            ]
            if let connection = try? open.database.makeBackgroundConnection(),
                let schema = try? await connection.schema()
            {
                entry["tables"] = .int(schema.tables.count)
                entry["views"] = .int(schema.views.count)
                if let info = try? await connection.info() {
                    entry["journal_mode"] = .string(info.journalMode)
                    entry["user_version"] = .int(info.userVersion)
                    entry["sqlite_version"] = .string(info.sqliteVersion)
                    if let size = info.fileSize { entry["size_bytes"] = .int(Int(size)) }
                }
            }
            databases.append(.object(entry))
        }
        return try Self.result(["databases": .array(databases)])
    }

    func listTables(_ arguments: ListTablesArguments) async throws -> CallTool.Result {
        let open = try await database(named: arguments.database)
        let connection = try open.database.makeBackgroundConnection()
        let schema = try await connection.schema()
        let coreData = try? await connection.coreDataStore()
        var summaries = schema.tables + schema.views
        if arguments.includeSystem == true { summaries += schema.system }
        var tables: [Value] = []
        for summary in summaries where arguments.includeSystem == true || !summary.isSystem {
            var entry: [String: Value] = [
                "name": .string(summary.name),
                "type": .string(summary.kind.rawValue),
                "columns": .int(summary.columnCount),
            ]
            if summary.isWithoutRowID { entry["without_rowid"] = true }
            if summary.isStrict { entry["strict"] = true }
            if summary.kind == .table, let table = coreData?.table(named: summary.name) {
                entry["core_data"] = Self.coreData(table, in: coreData)
            }
            if summary.kind == .table, let description = try? await connection.describe(summary) {
                Self.add(try? await connection.estimatedRowCount(description), to: &entry)
            }
            tables.append(.object(entry))
        }
        return try Self.result(["database": .string(open.url.path), "tables": .array(tables)])
    }

    func describeTable(_ arguments: DescribeTableArguments) async throws -> CallTool.Result {
        let open = try await database(named: arguments.database)
        let connection = try open.database.makeBackgroundConnection()
        let summary = try Self.summary(named: arguments.table, in: try await connection.schema())
        let structure = try await connection.structure(of: summary)
        let coreData = summary.kind == .table && summary.ref.schema == "main" ? try? await connection.coreDataStore() : nil
        let coreDataTable = coreData?.table(named: summary.name)
        var entry: [String: Value] = [
            "name": .string(summary.name),
            "type": .string(summary.kind.rawValue),
        ]
        if summary.isWithoutRowID { entry["without_rowid"] = true }
        if summary.isStrict { entry["strict"] = true }
        if let sql = structure.sql { entry["sql"] = .string(sql) }
        if let module = structure.module { entry["module"] = .string(module) }
        if let unavailable = structure.unavailable { entry["unavailable"] = .string(unavailable.localizedDescription) }
        if let coreDataTable { entry["core_data"] = Self.coreData(coreDataTable, in: coreData) }
        if let table = structure.table {
            entry["columns"] = .array(table.columns.map { Self.column($0, coreData: coreDataTable?.columns[$0.name]) })
            if !table.foreignKeys.isEmpty { entry["foreign_keys"] = .array(Self.foreignKeys(table.foreignKeys)) }
            if !table.indexes.isEmpty { entry["indexes"] = .array(table.indexes.map(Self.index)) }
            if summary.kind == .table {
                Self.add(try? await connection.estimatedRowCount(table), to: &entry)
            }
        }
        if !structure.referencedBy.isEmpty {
            entry["referenced_by"] = .array(
                structure.referencedBy.map { incoming in
                    var reference: [String: Value] = [
                        "table": .string(incoming.table.name),
                        "columns": .array(incoming.key.originColumns.map(Value.string)),
                        "references_columns": .array(incoming.key.destinationColumns.map { $0.map(Value.string) ?? .null }),
                    ]
                    if incoming.key.isFromCoreDataModel { reference["from_core_data_model"] = true }
                    return .object(reference)
                })
        }
        if !structure.triggers.isEmpty {
            entry["triggers"] = .array(structure.triggers.map { ["name": .string($0.name), "sql": .string($0.sql)] })
        }
        return try Self.result(.object(entry))
    }

    func runQuery(_ arguments: RunQueryArguments) async throws -> CallTool.Result {
        let limit = min(max(arguments.limit ?? Self.defaultRowLimit, 1), Self.maxRowLimit)
        let open = try await database(named: arguments.database)
        let connection = try open.database.makeBackgroundConnection()
        let start = ContinuousClock.now
        let (prepared, values) = try await withTimeout(on: connection) {
            let prepared = try await connection.describeQuery(arguments.sql, name: "Query")
            let query = BrowseQuery(prepared.description)
            let values = try await connection.fetchValues(query, at: (0...limit).map(RowLocator.position))
            return (prepared, values)
        }
        let elapsed = ContinuousClock.now - start
        let columns = prepared.description.browsableColumns
        var rows: [Value] = []
        var budget = Self.resultBudget
        for row in values.prefix(limit) {
            let encoded = row.map(CellJSON.value)
            budget -= encoded.reduce(0) { $0 + CellJSON.size(of: $1) }
            if budget < 0, !rows.isEmpty { break }
            rows.append(.array(encoded))
        }
        var result: [String: Value] = [
            "database": .string(open.url.path),
            "columns": .array(
                columns.map { column in
                    column.declaredType.isEmpty
                        ? ["name": .string(column.name)]
                        : ["name": .string(column.name), "type": .string(column.declaredType)]
                }),
            "rows": .array(rows),
            "row_count": .int(rows.count),
            "truncated": .bool(values.count > rows.count || prepared.isTruncated),
            "elapsed_ms": .int(Int(elapsed / .milliseconds(1))),
        ]
        if rows.count < min(values.count, limit) {
            result["note"] = "Rows stopped early to keep the result small; select fewer columns or rows."
        }
        return try Self.result(.object(result))
    }

    func getSelection() async throws -> CallTool.Result {
        guard let selection = await host.selection() else {
            throw TabletMCPError("No database window is open in Tablet.")
        }
        var result: [String: Value] = ["database": .string(selection.database.url.path)]
        switch selection.source {
        case .table(let name):
            result["table"] = .string(name)
        case .query(let name, let sql):
            result["query"] = ["name": .string(name), "sql": .string(sql)]
        }
        if !selection.query.sort.isEmpty {
            result["sort"] = .array(
                selection.query.sort.map { ["column": .string($0.column), "ascending": .bool($0.ascending)] })
        }
        if !selection.filters.isEmpty { result["filters"] = .array(selection.filters.map(Value.string)) }
        Self.add(selection.rowCount, to: &result)

        let columns = selection.query.columns
        var values: [[DatabaseValue]] = []
        let locators = Array(zip(selection.selectedRows, selection.locators).prefix(Self.maxSelectedRows).map(\.1))
        if !locators.isEmpty {
            let connection = try selection.database.database.makeBackgroundConnection()
            values = try await withTimeout(on: connection) {
                // One read per row keeps rows matched to their positions when one has gone.
                var rows: [[DatabaseValue]] = []
                for locator in locators {
                    rows.append(try await connection.fetchValues(selection.query, at: [locator]).first ?? [])
                }
                return rows
            }
        }
        if let focus = selection.focus {
            var focused: [String: Value] = ["row": .int(focus.row + 1), "column": .string(focus.column)]
            if let index = selection.selectedRows.firstIndex(of: focus.row), index < values.count,
                let column = columns.firstIndex(of: focus.column), column < values[index].count
            {
                focused["value"] = CellJSON.value(values[index][column])
            }
            result["focused_cell"] = .object(focused)
        }
        result["selected_row_count"] = .int(selection.selectedRowCount)
        if !values.isEmpty {
            var rows: [Value] = []
            for (index, row) in values.enumerated() where !row.isEmpty {
                var object: [String: Value] = [:]
                for (column, value) in zip(columns, row) { object[column] = CellJSON.value(value) }
                rows.append(["row": .int(selection.selectedRows[index] + 1), "values": .object(object)])
            }
            result["selected_rows"] = .array(rows)
            if selection.selectedRowCount > rows.count {
                result["note"] = .string("Only the first \(rows.count) selected rows are included.")
            }
        }
        return try Self.result(.object(result))
    }

    func show(_ arguments: ShowArguments) async throws -> CallTool.Result {
        let open = try await database(named: arguments.database)
        let request: ShowRequest
        switch (arguments.table?.nilIfBlank, arguments.sql?.nilIfBlank) {
        case (let table?, nil):
            let schema = try await open.database.makeBackgroundConnection().schema()
            let name = try Self.summary(named: table, in: schema).name
            request = ShowRequest(.table(name, filter: arguments.filter?.nilIfBlank))
        case (nil, let sql?):
            guard arguments.filter?.nilIfBlank == nil else { throw TabletMCPError("`filter` goes with `table`, not `sql`.") }
            // Check it here, so a statement that can't run is the tool's error, not the window's.
            _ = try await open.database.makeBackgroundConnection().describeQuery(sql, name: "Query")
            request = ShowRequest(.query(sql))
        default:
            throw TabletMCPError("Pass either `table` or `sql`.")
        }
        return .text(try await host.show(request, in: open))
    }

    // MARK: Helpers

    func database(named name: String?) async throws -> OpenDatabase {
        try Self.resolve(name, in: await host.openDatabases())
    }

    static func resolve(_ name: String?, in databases: [OpenDatabase]) throws -> OpenDatabase {
        guard !databases.isEmpty else {
            throw TabletMCPError("No database is open in Tablet. Ask the user to open one with File ▸ Open….")
        }
        guard let name = name?.nilIfBlank else { return databases.first { $0.isFrontmost } ?? databases[0] }
        let path = URL(fileURLWithPath: (name as NSString).expandingTildeInPath).standardizedFileURL.path
        let matches: [[OpenDatabase]] = [
            databases.filter { $0.url.standardizedFileURL.path == path },
            databases.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame },
            databases.filter { $0.url.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(name) == .orderedSame },
        ]
        for candidates in matches where !candidates.isEmpty {
            guard candidates.count == 1 else {
                let paths = candidates.map(\.url.path).joined(separator: ", ")
                throw TabletMCPError("More than one open database is called “\(name)”: \(paths). Pass its path instead.")
            }
            return candidates[0]
        }
        let open = databases.map(\.url.path).joined(separator: ", ")
        throw TabletMCPError("No database open in Tablet matches “\(name)”. Open databases: \(open).")
    }

    static func summary(named name: String, in schema: DatabaseSchema) throws -> TableSummary {
        let all = schema.all
        if let exact = all.first(where: { $0.name == name }) { return exact }
        if let folded = all.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return folded }
        let names = (schema.tables + schema.views).filter { !$0.isSystem }.map(\.name)
        let listed = names.prefix(40).joined(separator: ", ") + (names.count > 40 ? ", …" : "")
        throw TabletMCPError("No table or view is named “\(name)”. Tables and views: \(listed.isEmpty ? "none" : listed).")
    }

    /// Runs `body`, interrupting `connection` if it takes longer than ``timeout``.
    func withTimeout<T: Sendable>(on connection: SQLiteDatabase, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let timeout = timeout
        return try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let value = first else {
                connection.interrupt()
                let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
                throw TabletMCPError("The query took longer than \(seconds.formatted()) seconds and was stopped.")
            }
            return value
        }
    }

    /// What a Core Data table is: its entity (or relationship), and the entities whose rows it holds.
    static func coreData(_ table: CoreDataStore.Table, in store: CoreDataStore?) -> Value {
        var entry: [String: Value] = ["name": .string(table.title)]
        switch table.kind {
        case .entity: entry["kind"] = "entity"
        case .join: entry["kind"] = "many_to_many_join"
        case .system: entry["kind"] = "core_data_internal"
        }
        if table.entities.count > 1 {
            entry["entities"] = .object(
                Dictionary(
                    table.entities.compactMap { id in store?.entities[id].map { (String(id), Value.string($0.name)) } },
                    uniquingKeysWith: { first, _ in first }))
        }
        return .object(entry)
    }

    static func column(_ column: SQLiteCore.ColumnInfo, coreData: CoreDataStore.Column? = nil) -> Value {
        var entry: [String: Value] = ["name": .string(column.name), "type": .string(column.declaredType)]
        if let coreData {
            if coreData.name != column.name { entry["core_data_name"] = .string(coreData.name) }
            let role: String =
                switch coreData.role {
                case .primaryKey: "primary_key"
                case .entity: "entity_number (Z_ENT; see core_data.entities)"
                case .version: "save_count"
                case .attribute(.date): "date (seconds since 2001-01-01 00:00:00 UTC)"
                case .attribute(let type): type.rawValue
                case .toOne(let table): "to_one (Z_PK of \(table))"
                case .toOneEntity: "entity_number of the to-one destination"
                case .order: "position in an ordered relationship"
                case .joinKey(let table): "Z_PK of \(table)"
                }
            entry["core_data_role"] = .string(role)
        }
        if column.isNotNull { entry["not_null"] = true }
        if column.primaryKeyPosition > 0 { entry["primary_key_position"] = .int(column.primaryKeyPosition) }
        if let value = column.defaultValueSQL { entry["default"] = .string(value) }
        if column.isGenerated { entry["generated"] = true } else if column.hidden == 1 { entry["hidden"] = true }
        return .object(entry)
    }

    static func foreignKeys(_ keys: [SQLiteCore.ForeignKeyInfo]) -> [Value] {
        keys.map { key in
            var entry: [String: Value] = [
                "columns": .array(key.originColumns.map(Value.string)),
                "references_table": .string(key.destinationTable),
                "references_columns": .array(key.destinationColumns.map { $0.map(Value.string) ?? .null }),
            ]
            if key.onUpdate != "NO ACTION" { entry["on_update"] = .string(key.onUpdate) }
            if key.onDelete != "NO ACTION" { entry["on_delete"] = .string(key.onDelete) }
            if key.isFromCoreDataModel { entry["from_core_data_model"] = true }
            return .object(entry)
        }
    }

    static func index(_ index: SQLiteCore.IndexInfo) -> Value {
        var entry: [String: Value] = ["name": .string(index.name), "columns": .array(index.columns.map(Value.string))]
        if index.isUnique { entry["unique"] = true }
        if index.isPartial { entry["partial"] = true }
        if let sql = index.sql { entry["sql"] = .string(sql) }
        if index.origin != "c" {
            entry["origin"] = .string(index.origin == "pk" ? "primary key" : index.origin == "u" ? "unique constraint" : index.origin)
        }
        return .object(entry)
    }

    static func add(_ count: RowCount?, to entry: inout [String: Value]) {
        switch count {
        case .exact(let n)?: entry["rows"] = .int(n)
        case .estimated(let n)?:
            entry["rows"] = .int(n)
            entry["rows_approximate"] = true
        default: break
        }
    }

    /// A result with `value` as structured content, and as JSON text for clients that only read text.
    static func result(_ value: Value) throws -> CallTool.Result {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = String(decoding: try encoder.encode(value), as: UTF8.self)
        return CallTool.Result(content: [.text(text)], structuredContent: value)
    }
}

// MARK: - Arguments

struct NoArguments: Decodable, Sendable {}

struct ListTablesArguments: Decodable, Sendable {
    var database: String?
    var includeSystem: Bool?

    enum CodingKeys: String, CodingKey {
        case database
        case includeSystem = "include_system"
    }
}

struct DescribeTableArguments: Decodable, Sendable {
    var database: String?
    var table: String
}

struct RunQueryArguments: Decodable, Sendable {
    var database: String?
    var sql: String
    var limit: Int?
}

struct ShowArguments: Decodable, Sendable {
    var database: String?
    var table: String?
    var filter: String?
    var sql: String?
}

// MARK: - Values

/// How a database value appears in a tool result.
enum CellJSON {
    static let maxTextLength = 4_000
    static let maxInlineBlobBytes = 1_024

    static func value(_ value: DatabaseValue) -> Value {
        switch value.storage {
        case .null:
            return .null
        case .int64(let int):
            return .int(Int(int))
        case .double(let double):
            guard double.isFinite else { return .string(double.isNaN ? "NaN" : double > 0 ? "Infinity" : "-Infinity") }
            return .double(double)
        case .string(let string):
            guard string.count > maxTextLength else { return .string(string) }
            return ["text": .string(String(string.prefix(maxTextLength))), "length": .int(string.count)]
        case .blob(let data):
            var entry: [String: Value] = ["blob_bytes": .int(data.count)]
            if data.count <= maxInlineBlobBytes { entry["base64"] = .string(data.base64EncodedString()) }
            return .object(entry)
        }
    }

    /// Roughly how many bytes `value` takes as JSON.
    static func size(of value: Value) -> Int {
        switch value {
        case .string(let string): string.utf8.count + 3
        case .object(let object): object.reduce(2) { $0 + $1.key.utf8.count + 4 + size(of: $1.value) }
        case .array(let array): array.reduce(2) { $0 + size(of: $1) + 1 }
        default: 12
        }
    }
}

extension String {
    fileprivate var nilIfBlank: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
