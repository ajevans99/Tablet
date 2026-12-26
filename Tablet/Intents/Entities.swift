import AppIntents
import Foundation
import SQLiteCore

/// A database opened in Tablet before.
nonisolated struct DatabaseEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: "Database", numericFormat: "\(placeholder: .int) databases")
    static let defaultQuery = DatabaseQuery()

    let id: UUID
    private let entry: DatabaseLibrary.Entry

    @ComputedProperty(title: "Name") var name: String { entry.name }
    @ComputedProperty(title: "Folder") var folder: String { entry.folderName }
    @ComputedProperty(title: "Last Opened") var lastOpened: Date { entry.lastOpened }
    @ComputedProperty(title: "Tables") var tables: [String] { entry.tables.map { $0.title ?? $0.name } }

    init(_ entry: DatabaseLibrary.Entry) {
        id = entry.id
        self.entry = entry
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)", subtitle: "\(folder)", image: DisplayRepresentation.Image(systemName: "cylinder.split.1x2"))
    }
}

nonisolated struct DatabaseQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [DatabaseEntity] {
        let entries = DatabaseLibrary.shared.entries
        return identifiers.compactMap { id in entries.first { $0.id == id }.map(DatabaseEntity.init) }
    }

    func entities(matching string: String) async throws -> [DatabaseEntity] {
        DatabaseLibrary.shared.entries.filter { $0.name.localizedStandardContains(string) }.map(DatabaseEntity.init)
    }

    func suggestedEntities() async throws -> [DatabaseEntity] {
        DatabaseLibrary.shared.entries.map(DatabaseEntity.init)
    }
}

/// A table or view in a database opened in Tablet before. For a Core Data store, its name is
/// the entity's.
nonisolated struct TableEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: "Table", numericFormat: "\(placeholder: .int) tables")
    static let defaultQuery = TableQuery()

    /// The database's identifier and the table's name, as `<UUID>:<name>`.
    let id: String
    let databaseID: UUID
    /// The table's name in SQL.
    let tableName: String
    let isView: Bool
    private let title: String
    private let databaseName: String

    @ComputedProperty(title: "Name") var name: String { title }
    @ComputedProperty(title: "Database") var database: String { databaseName }

    init(_ table: DatabaseLibrary.Entry.Table, in entry: DatabaseLibrary.Entry) {
        id = "\(entry.id.uuidString):\(table.name)"
        databaseID = entry.id
        tableName = table.name
        isView = table.isView
        title = table.title ?? table.name
        databaseName = entry.name
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)", subtitle: "\(database)", image: DisplayRepresentation.Image(systemName: isView ? "eye" : "tablecells"))
    }

    /// The database and table an identifier names. Table names can hold colons; identifiers
    /// can't, so the first colon separates them.
    static func parse(_ id: String) -> (database: UUID, table: String)? {
        guard let colon = id.firstIndex(of: ":"), let database = UUID(uuidString: String(id[..<colon])) else { return nil }
        return (database, String(id[id.index(after: colon)...]))
    }
}

nonisolated struct TableQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [TableEntity] {
        let entries = DatabaseLibrary.shared.entries
        return identifiers.compactMap { id in
            guard let (databaseID, name) = TableEntity.parse(id), let entry = entries.first(where: { $0.id == databaseID }),
                let table = entry.tables.first(where: { $0.name == name })
            else { return nil }
            return TableEntity(table, in: entry)
        }
    }

    func entities(matching string: String) async throws -> [TableEntity] {
        all.filter { $0.name.localizedStandardContains(string) || $0.tableName.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [TableEntity] {
        all
    }

    private var all: [TableEntity] {
        DatabaseLibrary.shared.entries.flatMap { entry in entry.tables.map { TableEntity($0, in: entry) } }
    }
}

/// A query saved with a database in Tablet.
nonisolated struct SavedQueryEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: "Saved Query", numericFormat: "\(placeholder: .int) saved queries")
    static let defaultQuery = SavedQueryQuery()

    /// The database's identifier and the query's, as `<UUID>:<UUID>`.
    let id: String
    let databaseID: UUID
    private let query: SavedQuery
    private let databaseName: String

    @ComputedProperty(title: "Name") var name: String { query.name }
    @ComputedProperty(title: "SQL") var sql: String { query.sql }
    @ComputedProperty(title: "Database") var database: String { databaseName }

    init(_ query: SavedQuery, in entry: DatabaseLibrary.Entry) {
        id = "\(entry.id.uuidString):\(query.id.uuidString)"
        databaseID = entry.id
        self.query = query
        databaseName = entry.name
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(database)", image: DisplayRepresentation.Image(systemName: "text.page"))
    }
}

nonisolated struct SavedQueryQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [SavedQueryEntity] {
        let all = await self.all
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [SavedQueryEntity] {
        await all.filter { $0.name.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [SavedQueryEntity] {
        await all
    }

    private var all: [SavedQueryEntity] {
        get async {
            var result: [SavedQueryEntity] = []
            for entry in DatabaseLibrary.shared.entries {
                result += await DatabaseMemory.savedQueries(at: entry.path).map { SavedQueryEntity($0, in: entry) }
            }
            return result
        }
    }
}

/// A format for rows an action returns.
nonisolated enum RowFormatOption: String, AppEnum {
    case csv, json, tsv

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Format"
    static let caseDisplayRepresentations: [RowFormatOption: DisplayRepresentation] = [
        .csv: "CSV",
        .json: "JSON",
        .tsv: "Tab-Separated Text",
    ]

    var format: RowFormat {
        switch self {
        case .csv: .csv
        case .json: .json
        case .tsv: .tsv
        }
    }
}
