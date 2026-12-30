public import Foundation
import GRDB

/// What a Quick Look preview of a database shows: a summary of the file, its tables and views
/// with their row counts, and the first rows of a few tables. Reading it never scans a table, so
/// a large file previews as quickly as a small one.
///
/// A Core Data or SwiftData store shows its model's names: entities in place of `ZAUTHOR`,
/// properties in place of `ZFIRSTNAME`, dates counted from 2001 and `Z_ENT` numbers as names.
public struct DatabasePreview: Sendable, Hashable {
    public struct Limits: Sendable, Hashable {
        /// Tables and views listed; the rest are only counted.
        public var tables: Int
        /// Tables whose first rows are shown.
        public var sampledTables: Int
        /// Rows shown of each sampled table.
        public var rows: Int
        /// Columns shown of each sampled table.
        public var columns: Int
        /// Characters shown of a TEXT value.
        public var textLength: Int

        public init(tables: Int = 200, sampledTables: Int = 5, rows: Int = 20, columns: Int = 24, textLength: Int = 120) {
            self.tables = tables
            self.sampledTables = sampledTables
            self.rows = rows
            self.columns = columns
            self.textLength = textLength
        }
    }

    public struct Table: Sendable, Hashable {
        public var name: String
        /// The Core Data entity whose rows it holds, or `Author.books` for a join table.
        public var title: String?
        public var kind: TableSummary.Kind
        public var columnCount: Int
        /// Estimated from the rowid range or `sqlite_stat1`; exact when a sample read every row.
        /// Unknown for views and tables SQLite can't describe.
        public var rowCount: RowCount
    }

    /// A value as the preview shows it.
    public enum Value: Sendable, Hashable {
        case null
        case integer(Int64)
        case real(Double)
        /// The first characters of a TEXT value; `truncated` when more follow.
        case text(String, truncated: Bool)
        case blob(bytes: Int)
        /// A Core Data date, stored as seconds since 1 January 2001.
        case date(Date)
        /// A Core Data entity number (`Z_ENT`), by name.
        case entity(String)
    }

    public struct Sample: Sendable, Hashable {
        public var table: Table
        /// Column titles: Core Data property names where the model has them.
        public var columns: [String]
        /// Columns past ``Limits/columns`` that aren't shown.
        public var omittedColumns: Int
        public var rows: [[Value]]
    }

    public var fileName: String
    public var fileSize: Int64?
    public var header: DatabaseFileHeader
    /// How many entities the model has, for a Core Data or SwiftData store.
    public var coreDataEntities: Int?
    /// How many tables (virtual ones included) and views the database has.
    public var tableCount: Int
    public var viewCount: Int
    /// Tables, then views; a Core Data store's own tables last.
    public var tables: [Table]
    /// Tables and views past ``Limits/tables`` that aren't listed.
    public var omittedTables: Int
    public var samples: [Sample]
    /// The `-wal` and `-shm` files couldn't be opened (a sandboxed previewer isn't granted
    /// them), so the database was read `immutable`: changes still in the log aren't shown.
    public var ignoresWAL: Bool
}

// MARK: - Reading

extension DatabasePreview {
    /// Reads the preview of the database at `url`. A WAL database whose sidecars can't be opened
    /// is read `immutable` instead, and ``ignoresWAL`` says so.
    public static func read(_ url: URL, limits: Limits = Limits()) async throws -> DatabasePreview {
        let header = try DatabaseFileHeader(contentsOf: url)
        do {
            return try await read(SQLiteDatabase(url: url, mode: .readOnly), limits: limits)
        } catch let error as SQLiteCoreError where header.isWAL && error.isSidecarFailure {
            var preview = try await read(SQLiteDatabase(url: url, mode: .immutable), limits: limits)
            preview.ignoresWAL = true
            return preview
        }
    }

    static func read(_ database: SQLiteDatabase, limits: Limits) async throws -> DatabasePreview {
        let schema = try await database.schema()
        let coreData = try await database.coreDataStore()
        func coreDataTable(_ summary: TableSummary) -> CoreDataStore.Table? {
            summary.kind == .table ? coreData?.table(named: summary.name) : nil
        }

        let all = (schema.tables + schema.views).sorted { a, b in
            let aLast = coreDataTable(a)?.kind == .system
            let bLast = coreDataTable(b)?.kind == .system
            if aLast != bLast { return bLast }
            if (a.kind == .view) != (b.kind == .view) { return b.kind == .view }
            let aTitle = coreDataTable(a)?.title ?? a.name
            let bTitle = coreDataTable(b)?.title ?? b.name
            return aTitle.localizedStandardCompare(bTitle) == .orderedAscending
        }

        var tables: [Table] = []
        var samples: [Sample] = []
        for summary in all.prefix(limits.tables) {
            try Task.checkCancellation()
            let store = coreDataTable(summary)
            let description = try await orNil { try await database.describe(summary) }
            var table = Table(
                name: summary.name,
                title: store.map(\.title).flatMap { $0 == summary.name ? nil : $0 },
                kind: summary.kind,
                columnCount: description?.browsableColumns.count ?? summary.columnCount,
                rowCount: .unknown
            )
            if let description, summary.kind == .table {
                table.rowCount = try await orNil { try await database.estimatedRowCount(description) } ?? .unknown
                // Rows of a model's entities, or of a plain table, but not Core Data's bookkeeping.
                let sampled = store.map { $0.kind == .entity } ?? true
                if sampled, samples.count < limits.sampledTables, table.rowCount.value != 0,
                    let sample = try await orNil({ try await Self.sample(description, table: table, coreData: coreData, database: database, limits: limits) })
                {
                    table.rowCount = sample.table.rowCount
                    samples.append(sample)
                }
            }
            tables.append(table)
        }

        let fileSize = try? database.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        return DatabasePreview(
            fileName: database.url.lastPathComponent,
            fileSize: fileSize.map(Int64.init),
            header: database.header,
            coreDataEntities: coreData.map { store in store.entities.values.filter { $0.id < CoreDataStore.firstInternalEntity }.count },
            tableCount: schema.tables.count,
            viewCount: schema.views.count,
            tables: tables,
            omittedTables: max(0, all.count - limits.tables),
            samples: samples,
            ignoresWAL: database.mode == .immutable
        )
    }

    private static func sample(
        _ description: TableDescription, table: Table, coreData: CoreDataStore?, database: SQLiteDatabase, limits: Limits
    ) async throws -> Sample {
        let columns = description.browsableColumns
        let shown = Array(columns.prefix(limits.columns))
        let query = BrowseQuery(
            table: description.ref, columns: shown.map(\.name), rowKey: description.rowKey,
            textPreviewLength: limits.textLength, blobInlineLimit: 0
        )
        let page = try await database.fetchPage(query, start: .first, limit: limits.rows)

        let store = coreData?.table(named: description.ref.name)
        let roles = shown.map { store?.columns[$0.name] }
        let entityNames =
            coreData.map { store in
                Dictionary(store.entities.values.map { (Int64($0.id), $0.name) }, uniquingKeysWith: { first, _ in first })
            } ?? [:]

        var table = table
        if page.reachedEnd { table.rowCount = .exact(page.rows.count) }
        return Sample(
            table: table,
            columns: titles(of: shown, roles: roles),
            omittedColumns: columns.count - shown.count,
            rows: page.rows.map { row in
                zip(row, roles).map { cell, role in value(cell, role: role?.role, entityNames: entityNames) }
            }
        )
    }

    /// Property names in place of column names; `Entity.property` where two entities sharing a
    /// table both have the property.
    private static func titles(of columns: [ColumnInfo], roles: [CoreDataStore.Column?]) -> [String] {
        let plain = zip(columns, roles).map { column, role in role?.name ?? column.name }
        var counts: [String: Int] = [:]
        for title in plain { counts[title.lowercased(), default: 0] += 1 }
        return zip(plain, roles).map { title, role in
            guard counts[title.lowercased(), default: 0] > 1, let entity = role?.entity else { return title }
            return "\(entity).\(title)"
        }
    }

    private static func value(_ cell: Cell, role: CoreDataStore.Role?, entityNames: [Int64: String]) -> Value {
        switch (cell.value.storage, role) {
        case (.int64(let number), .entity?), (.int64(let number), .toOneEntity?):
            if let name = entityNames[number] { return .entity(name) }
        case (.int64(let seconds), .attribute(.date)?):
            if let date = referenceDate(Double(seconds)) { return .date(date) }
        case (.double(let seconds), .attribute(.date)?):
            if let date = referenceDate(seconds) { return .date(date) }
        default:
            break
        }
        switch cell.value.storage {
        case .null: return .null
        case .int64(let value): return .integer(value)
        case .double(let value): return .real(value)
        case .string(let text): return .text(text, truncated: cell.isTruncated)
        case .blob(let data): return .blob(bytes: cell.length ?? data.count)
        }
    }

    private static func referenceDate(_ seconds: Double) -> Date? {
        // Beyond about 3,000 years either way it's not a date.
        guard seconds.isFinite, abs(seconds) < 1e11 else { return nil }
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    /// `body`'s result, or `nil` if it fails for any reason but cancellation: one table SQLite
    /// can't read (a missing module, a damaged page) mustn't spoil the rest of the preview.
    private static func orNil<T>(_ body: () async throws -> T) async throws -> T? {
        do {
            return try await body()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }
}

extension SQLiteCoreError {
    /// A failure to open a WAL database's `-wal` or `-shm` file, which `immutable` mode avoids.
    var isSidecarFailure: Bool {
        switch self {
        case .cannotOpen, .accessDenied, .busy: true
        default: false
        }
    }
}

// MARK: - HTML

extension DatabasePreview {
    /// Presentation phrases, separate from database content and HTML markup. The caller can translate
    /// these in its own resource bundle without changing SQLiteCore's default English output.
    public enum Phrase: Sendable {
        case missingWAL, noTables, name, rows, columns, noRows, database, view, virtualTable
        case omittedTables(String)
        case approximateRows(String)
        case firstRows(String, String)
        case shownColumns(String, String)
        case showing(String)
        case showingBoth(String, String)
        case coreDataStore(Int)
        case tableCount(Int)
        case viewCount(Int)
        case userVersion(UInt32)

        public var english: String {
            switch self {
            case .missingWAL: "Recent changes may be missing because Quick Look couldn’t read the write-ahead log."
            case .noTables: "No tables."
            case .name: "Name"
            case .rows: "Rows"
            case .columns: "Columns"
            case .noRows: "No rows."
            case .database: "SQLite database"
            case .view: "view"
            case .virtualTable: "virtual table"
            case .omittedTables(let count): "\(count) more not shown."
            case .approximateRows(let count): "about \(count)"
            case .firstRows(let shown, let total): "the first \(shown) of \(total) rows"
            case .shownColumns(let shown, let total): "\(shown) of \(total) columns"
            case .showing(let detail): "Showing \(detail)."
            case .showingBoth(let first, let second): "Showing \(first) and \(second)."
            case .coreDataStore(let count): "Core Data store, \(count) \(count == 1 ? "entity" : "entities")"
            case .tableCount(let count): "\(count.formatted()) \(count == 1 ? "table" : "tables")"
            case .viewCount(let count): "\(count.formatted()) \(count == 1 ? "view" : "views")"
            case .userVersion(let version): "user version \(version)"
            }
        }
    }

    /// The preview as a self-contained HTML page (no scripts, no external resources) that follows
    /// the system's light or dark appearance. Dates are shown in `timeZone`.
    public func html(timeZone: TimeZone = .current) -> String {
        html(timeZone: timeZone, localize: { $0.english })
    }

    /// All returned phrases are escaped as text, like database content; the translator never supplies HTML.
    public func html(timeZone: TimeZone = .current, localize: (Phrase) -> String) -> String {
        let dateStyle = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day().dateSeparator(.dash)
            .dateTimeSeparator(.space).time(includingFractionalSeconds: false).timeSeparator(.colon)
        var out = """
            <!DOCTYPE html>
            <html><head><meta charset="utf-8"><meta name="color-scheme" content="light dark">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>\(Self.escape(fileName))</title>
            <style>\(Self.css)</style>
            </head><body>
            <h1>\(Self.escape(fileName))</h1>
            <p class="meta">\(Self.escape(summaryLine(localize: localize)))</p>

            """
        if ignoresWAL {
            out += "<p class=\"note\">\(Self.escape(localize(.missingWAL)))</p>\n"
        }

        if tables.isEmpty {
            out += "<p class=\"meta\">\(Self.escape(localize(.noTables)))</p>\n"
        } else {
            out +=
                "<table class=\"list\"><thead><tr><th>\(Self.escape(localize(.name)))</th><th class=\"num\">\(Self.escape(localize(.rows)))</th><th class=\"num\">\(Self.escape(localize(.columns)))</th></tr></thead><tbody>\n"
            for table in tables {
                out += "<tr><td>\(Self.nameHTML(table, localize: localize))</td><td class=\"num\">\(Self.escape(Self.rowCountText(table)))</td>"
                out += "<td class=\"num\">\(table.columnCount)</td></tr>\n"
            }
            out += "</tbody></table>\n"
            if omittedTables > 0 {
                out += "<p class=\"more\">\(Self.escape(localize(.omittedTables(omittedTables.formatted()))))</p>\n"
            }
        }

        for sample in samples {
            out += "<h2>\(Self.nameHTML(sample.table, localize: localize))</h2>\n"
            guard !sample.rows.isEmpty else {
                out += "<p class=\"meta\">\(Self.escape(localize(.noRows)))</p>\n"
                continue
            }
            out += "<div class=\"scroll\"><table class=\"rows\"><thead><tr>"
            for column in sample.columns { out += "<th>\(Self.escape(column))</th>" }
            out += "</tr></thead><tbody>\n"
            for row in sample.rows {
                out += "<tr>"
                for value in row { out += Self.cellHTML(value, dateStyle: dateStyle) }
                out += "</tr>\n"
            }
            out += "</tbody></table></div>\n"
            var shown: [String] = []
            if let total = sample.table.rowCount.value, total > sample.rows.count {
                let of = sample.table.rowCount.isExact ? total.formatted() : localize(.approximateRows(total.formatted()))
                shown.append(localize(.firstRows(sample.rows.count.formatted(), of)))
            }
            if sample.omittedColumns > 0 {
                shown.append(localize(.shownColumns(sample.columns.count.formatted(), (sample.columns.count + sample.omittedColumns).formatted())))
            }
            if let first = shown.first {
                let detail = shown.count == 2 ? localize(.showingBoth(first, shown[1])) : localize(.showing(first))
                out += "<p class=\"more\">\(Self.escape(detail))</p>\n"
            }
        }
        out += "</body></html>\n"
        return out
    }

    /// "Core Data store, 6 entities · 1.2 MB · 9 tables, 1 view · WAL · UTF-16le · user version 3".
    private func summaryLine(localize: (Phrase) -> String) -> String {
        var parts: [String] = []
        if let coreDataEntities {
            parts.append(localize(.coreDataStore(coreDataEntities)))
        } else {
            parts.append(localize(.database))
        }
        if let fileSize { parts.append(ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)) }
        var counts = localize(.tableCount(tableCount))
        if viewCount > 0 { counts += ", " + localize(.viewCount(viewCount)) }
        parts.append(counts)
        if header.isWAL { parts.append("WAL") }
        switch header.textEncoding {
        case .utf16le?: parts.append("UTF-16le")
        case .utf16be?: parts.append("UTF-16be")
        case .utf8?, nil: break
        }
        if header.userVersion != 0 { parts.append(localize(.userVersion(header.userVersion))) }
        return parts.joined(separator: " · ")
    }

    private static func rowCountText(_ table: Table) -> String {
        guard let count = table.rowCount.value else { return "—" }
        return table.rowCount.isExact ? count.formatted() : "≈ \(count.formatted())"
    }

    private static func nameHTML(_ table: Table, localize: (Phrase) -> String) -> String {
        var html = escape(table.title ?? table.name)
        if table.title != nil { html += " <span class=\"sub\">\(escape(table.name))</span>" }
        switch table.kind {
        case .view: html += " <span class=\"sub\">\(escape(localize(.view)))</span>"
        case .virtual: html += " <span class=\"sub\">\(escape(localize(.virtualTable)))</span>"
        case .table, .shadow, .query: break
        }
        return html
    }

    private static func cellHTML(_ value: Value, dateStyle: Date.ISO8601FormatStyle) -> String {
        switch value {
        case .null:
            return "<td class=\"null\">NULL</td>"
        case .integer(let number):
            return "<td class=\"num\">\(number)</td>"
        case .real(let number):
            return "<td class=\"num\">\(number)</td>"
        case .text(let text, let truncated):
            var line = ""
            for character in text {
                switch character {
                case "\r\n", "\n", "\r": line.append("⏎")
                case "\t": line.append("⇥")
                default: line.append(character)
                }
            }
            if truncated { line.append("…") }
            return "<td>\(escape(line))</td>"
        case .blob(let bytes):
            return "<td class=\"null\">BLOB, \(escape(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)))</td>"
        case .date(let date):
            return "<td>\(escape(dateStyle.format(date)))</td>"
        case .entity(let name):
            return "<td>\(escape(name))</td>"
        }
    }

    /// Escapes by Unicode scalar, not by `Character`: a prepended mark such as U+0600 joins the
    /// `<` after it into one grapheme cluster, which would otherwise slip through.
    static func escape(_ string: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in string.unicodeScalars {
            switch scalar {
            case "&": out.append(contentsOf: "&amp;".unicodeScalars)
            case "<": out.append(contentsOf: "&lt;".unicodeScalars)
            case ">": out.append(contentsOf: "&gt;".unicodeScalars)
            case "\"": out.append(contentsOf: "&quot;".unicodeScalars)
            case "'": out.append(contentsOf: "&#39;".unicodeScalars)
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    private static let css = """
        :root { color-scheme: light dark; --text: #1d1d1f; --secondary: #6e6e73; --rule: #d2d2d7; }
        @media (prefers-color-scheme: dark) { :root { --text: #f5f5f7; --secondary: #98989d; --rule: #3a3a3c; } }
        body { font: 13px -apple-system, system-ui, sans-serif; color: var(--text); margin: 20px 24px; }
        @media (max-width: 600px) { body { margin: 16px; } }
        h1 { font-size: 20px; font-weight: 600; margin: 0 0 2px; }
        h2 { font-size: 15px; font-weight: 600; margin: 28px 0 8px; }
        .meta, .more, .sub, .null { color: var(--secondary); }
        .sub { font-weight: normal; font-size: 12px; }
        .note { color: #b25000; }
        @media (prefers-color-scheme: dark) { .note { color: #ffb340; } }
        .more { font-size: 12px; margin-top: 6px; }
        table { border-collapse: collapse; font-variant-numeric: tabular-nums; }
        th, td { text-align: left; padding: 3px 14px 3px 0; border-bottom: 1px solid var(--rule); white-space: nowrap; }
        th { font-weight: 600; }
        .num { text-align: right; }
        .list { margin-top: 16px; }
        .list td:first-child { padding-right: 32px; }
        .scroll { overflow-x: auto; }
        .rows td { font: 12px ui-monospace, "SF Mono", Menlo, monospace; max-width: 360px; overflow: hidden; text-overflow: ellipsis; }
        .rows .null { font-style: italic; }
        """
}
