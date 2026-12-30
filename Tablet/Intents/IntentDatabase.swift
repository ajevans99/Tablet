import AppIntents
import Foundation
import SQLiteCore
import UniformTypeIdentifiers

/// An error an action reports in Shortcuts or Siri.
nonisolated struct IntentError: Error, CustomLocalizedStringResourceConvertible {
    let localizedStringResource: LocalizedStringResource

    init(_ message: LocalizedStringResource) {
        localizedStringResource = message
    }

    static func notFound(_ name: String) -> IntentError {
        IntentError("Tablet can’t find “\(name)”. Open it in Tablet again, then try again.")
    }
}

/// A database from the ``DatabaseLibrary``, opened read-only for one action.
nonisolated struct IntentDatabase {
    /// How long an action's query can run. Actions outside the app get about 30 seconds.
    static let timeout = Duration.seconds(20)
    /// How many rows a result shows in Shortcuts or Siri.
    static let previewRows = 8

    let entry: DatabaseLibrary.Entry
    let opened: OpenedDatabase
    var database: SQLiteDatabase { opened.database }

    /// Opens the database with identifier `id` for the length of `body`.
    static func open<T>(_ id: UUID, _ body: (IntentDatabase) async throws -> T) async throws -> T {
        guard let entry = DatabaseLibrary.shared.entry(id: id) else {
            throw IntentError("Tablet no longer has that database. Open it in Tablet, then try again.")
        }
        let url: URL
        let isStale: Bool
        do {
            (url, isStale) = try DatabaseLibrary.resolve(entry.bookmark)
        } catch {
            throw IntentError.notFound(entry.name)
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        if isStale, let bookmark = try? DatabaseLibrary.bookmark(for: url) {
            DatabaseLibrary.shared.refresh(entry, bookmark: bookmark)
        }
        let reader = DatabaseFileReader(
            mode: .readOnly, requestsSidecarAccess: true, fallsBackToImmutable: true, preparesFirstTable: false)
        switch await reader.read(from: url) {
        case .opened(let opened):
            return try await body(IntentDatabase(entry: entry, opened: opened))
        case .failed(let failure):
            throw IntentError("\(failure.message)")
        }
    }

    /// The table or view named `name`.
    func summary(named name: String) throws -> TableSummary {
        let schema = opened.schema
        guard let summary = schema.all.first(where: { $0.name == name }) ?? schema.all.first(where: { $0.name.isSameSQLName(as: name) })
        else {
            throw IntentError("“\(entry.name)” no longer has a table named “\(name)”.")
        }
        return summary
    }

    /// The name people know a table by: its Core Data entity, or else its own.
    func title(of summary: TableSummary) -> String {
        opened.coreData?.title(of: summary) ?? summary.name
    }

    /// Runs `body`, interrupting the database if it takes longer than ``timeout``.
    func withTimeout<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let database = self.database
        return try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(for: Self.timeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let value = first else {
                database.interrupt()
                throw IntentError("The query took longer than \(Int(Self.timeout.components.seconds)) seconds and was stopped.")
            }
            return value
        }
    }

    /// Checks that `sql` only reads, and describes its rows.
    func prepare(_ sql: String, name: String) async throws -> PreparedQuery {
        let database = self.database
        do {
            return try await withTimeout { try await database.describeQuery(sql, name: name) }
        } catch let error as SQLiteCoreError {
            throw IntentError("\(DisplayError.text(error))")
        }
    }

    /// Writes the rows of `query` to a file, and reads the first few to show.
    func result(of query: BrowseQuery, description: TableDescription, name: String, format: RowFormat) async throws -> RowsResult {
        let database = self.database
        let url = try TemporaryFiles.makeURL(in: "Intents", name: name, fileExtension: format.fileExtension)
        let count = try await withTimeout { try await database.export(query, as: format, to: url) }
        let shown = min(count, Self.previewRows)
        let values = shown == 0 ? [] : try await withTimeout { try await database.fetchValues(query, at: (0..<shown).map(RowLocator.position)) }
        let columns = GridColumn.columns(for: description, coreData: opened.coreData).filter { query.columns.contains($0.name) }
        let rows = values.map { row in
            zip(row, columns).map { value, column in CellFormatter.content(for: Cell(value: value), column: column).snippetText }
        }
        return RowsResult(
            title: name,
            columns: columns.map(\.title),
            rows: rows,
            rowCount: count,
            file: IntentFile(fileURL: url, filename: url.lastPathComponent, type: format.contentType)
        )
    }
}

/// Rows an action read, for its snippet and output.
nonisolated struct RowsResult: Sendable {
    var title: String
    var columns: [String]
    var rows: [[String]]
    var rowCount: Int
    var file: IntentFile

    /// The value of a one-row, one-column result, which Siri can say.
    var singleValue: String? {
        rowCount == 1 && columns.count == 1 ? rows.first?.first : nil
    }

    /// What Siri says about the result.
    var dialog: IntentDialog {
        if let singleValue { return "\(singleValue)" }
        return "\(title): \(Self.rows(rowCount))."
    }

    /// “1 row”, “2 rows”.
    static func rows(_ count: Int) -> String {
        count == 1 ? String(localized: "1 row") : String(localized: "\(count.formatted()) rows")
    }
}

nonisolated extension CellContent {
    /// The cell as text in a snippet, which has no room for symbols.
    var snippetText: String {
        switch kind {
        case .null: "NULL"
        case .boolean(let value): value ? "true" : "false"
        default: text.isEmpty ? "“”" : text
        }
    }
}

nonisolated extension RowFormat {
    var contentType: UTType {
        switch self {
        case .csv: .commaSeparatedText
        case .tsv: .tabSeparatedText
        case .json: .json
        }
    }
}

/// Files that actions return, and exports to share. Each goes in a new folder, so it keeps its
/// name, and folders older than a day are removed the next time one is made.
nonisolated enum TemporaryFiles {
    static func makeURL(in directory: String, name: String, fileExtension: String) throws -> URL {
        let root = URL.temporaryDirectory.appending(path: directory, directoryHint: .isDirectory)
        removeOld(in: root)
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = name.replacing(/[\/:]/, with: "-")
        return folder.appending(path: "\(safe.isEmpty ? "Rows" : safe).\(fileExtension)")
    }

    private static func removeOld(in root: URL) {
        let manager = FileManager.default
        guard let folders = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey]) else { return }
        let cutoff = Date.now.addingTimeInterval(-24 * 60 * 60)
        for folder in folders {
            let created = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if created < cutoff { try? manager.removeItem(at: folder) }
        }
    }
}

nonisolated extension IntentDatabase {
    /// The tables and views as SQL, for a language model to write queries with. Core Data
    /// tables note the model's names for them and their columns. Stops near `characterLimit`.
    func schemaText(characterLimit: Int = 12_000) async throws -> String {
        let coreData = opened.coreData
        let summaries = (opened.schema.tables + opened.schema.views).filter { summary in
            !summary.isSystem && coreData?.table(for: summary)?.kind != .system
        }
        let database = self.database
        let descriptions = try await withTimeout { try await database.describeEach(summaries) }
        var parts: [String] = []
        var length = 0
        for (index, description) in descriptions.enumerated() {
            let text =
                if let coreData, let table = coreData.table(for: description.summary) {
                    Self.describe(description, as: table, in: coreData)
                } else {
                    description.sql.map {
                        $0.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ") + ";"
                    } ?? "-- \(description.ref.name)"
                }
            if length + text.count > characterLimit {
                parts.append("-- \(descriptions.count - index) more tables and views aren’t shown.")
                break
            }
            parts.append(text)
            length += text.count
        }
        return parts.joined(separator: "\n")
    }

    /// A Core Data table in one line: the entity it holds, and its columns with the model's
    /// names for them.
    private static func describe(_ description: TableDescription, as table: CoreDataStore.Table, in store: CoreDataStore) -> String {
        var text =
            table.kind == .join
            ? "Table \(description.ref.name) holds the Core Data many-to-many relationship \(table.title)."
            : "Table \(description.ref.name) holds Core Data entity \(table.title)."
        if table.entities.count > 1 {
            let names = table.entities.compactMap { id in store.entities[id].map { "\($0.name) is \(id)" } }
            text += " Z_ENT is each row’s entity: \(names.joined(separator: ", "))."
        }
        let columns = description.columns.filter { $0.hidden != 1 }.map { column -> String in
            let name = column.declaredType.isEmpty ? column.name : "\(column.name) \(column.declaredType)"
            guard let property = table.columns[column.name] else { return name }
            switch property.role {
            case .primaryKey: return "\(name), the primary key"
            case .entity, .version, .toOneEntity, .order: return name
            case .attribute(.date): return "\(name) is \(property.name), a date in seconds since 2001-01-01"
            case .attribute(.boolean): return "\(name) is \(property.name), 0 or 1"
            case .attribute: return "\(name) is \(property.name)"
            case .toOne(let target): return "\(name) is \(property.name), the Z_PK of a row in \(target)"
            case .joinKey(let target): return "\(name) is the Z_PK of a row in \(target)"
            }
        }
        return text + " Columns: \(columns.joined(separator: "; "))."
    }
}
