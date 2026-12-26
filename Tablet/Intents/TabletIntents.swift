import AppIntents
import Foundation
import SQLiteCore
import SwiftUI

struct OpenDatabaseIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Database"
    // App Store Connect rejects descriptions that name Apple or its devices (ITMS-90626).
    static let description = IntentDescription(
        "Opens a database in Tablet. On some devices, you need to open it in Tablet yourself first.")
    #if os(macOS)
    static let supportedModes: IntentModes = .foreground(.immediate)
    #else
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    #endif

    @Parameter(title: "Database")
    var target: DatabaseEntity

    func perform() async throws -> some IntentResult {
        guard let entry = DatabaseLibrary.shared.entry(id: target.id) else { throw IntentError.notFound(target.name) }
        try await show(entry, table: nil)
        return .result()
    }
}

struct OpenTableIntent: OpenIntent {
    static let title: LocalizedStringResource = "Show Table"
    static let description = IntentDescription(
        "Shows a table or view in Tablet. On some devices, you need to open its database in Tablet yourself first.")
    #if os(macOS)
    static let supportedModes: IntentModes = .foreground(.immediate)
    #else
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    #endif

    @Parameter(title: "Table")
    var target: TableEntity

    func perform() async throws -> some IntentResult {
        guard let entry = DatabaseLibrary.shared.entry(id: target.databaseID) else { throw IntentError.notFound(target.database) }
        try await show(entry, table: target.tableName)
        return .result()
    }
}

extension OpenIntent {
    /// Brings Tablet forward to show a database. On iPhone, iPad and Apple Vision Pro, the
    /// action starts in the background and stays there if the database isn't open, so its
    /// error shows in Shortcuts or Siri rather than behind Tablet. The Mac can always open it.
    fileprivate func show(_ entry: DatabaseLibrary.Entry, table: String?) async throws {
        #if !os(macOS)
        try IntentNavigator.shared.checkCanShow(entry)
        try await continueInForeground(alwaysConfirm: false)
        #endif
        try await IntentNavigator.shared.show(entry, table: table)
    }
}

struct CountRowsIntent: AppIntent {
    static let title: LocalizedStringResource = "Count Rows"
    static let description = IntentDescription("Counts the rows in a table or view.", resultValueName: "Row Count")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Table")
    var table: TableEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Count rows in \(\.$table)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let name = table.tableName
        let count = try await IntentDatabase.open(table.databaseID) { opened in
            let ref = try opened.summary(named: name).ref
            let database = opened.database
            return try await opened.withTimeout { try await database.exactRowCount(ref) }
        }
        return .result(value: count, dialog: "\(table.name) has \(RowsResult.rows(count)).")
    }
}

struct ExportTableIntent: AppIntent {
    static let title: LocalizedStringResource = "Export Table"
    static let description = IntentDescription(
        "Returns the rows of a table or view as a CSV, JSON or tab-separated file.", resultValueName: "File")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Table")
    var table: TableEntity

    @Parameter(title: "Format", default: .csv)
    var format: RowFormatOption

    static var parameterSummary: some ParameterSummary {
        Summary("Export \(\.$table) as \(\.$format)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog & ShowsSnippetView {
        let name = table.tableName
        let title = table.name
        let format = format.format
        let result = try await IntentDatabase.open(table.databaseID) { opened in
            let summary = try opened.summary(named: name)
            let database = opened.database
            let description = try await opened.withTimeout { try await database.describe(summary) }
            return try await opened.result(of: BrowseQuery(description), description: description, name: title, format: format)
        }
        return .result(value: result.file, dialog: result.dialog, view: RowsSnippetView(result: result))
    }
}

struct RunSQLIntent: AppIntent {
    static let title: LocalizedStringResource = "Run SQL"
    static let description = IntentDescription(
        "Runs a read-only SQL statement on a database and returns its rows as a file. Statements that would change the database don’t run.",
        resultValueName: "Rows")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Database")
    var database: DatabaseEntity

    @Parameter(
        title: "SQL", description: "One SQLite statement that reads, such as SELECT, WITH or PRAGMA table_info.",
        inputOptions: String.IntentInputOptions(
            keyboardType: .asciiCapable, capitalizationType: .none, multiline: true, autocorrect: false, smartQuotes: false,
            smartDashes: false))
    var sql: String

    @Parameter(title: "Format", default: .csv)
    var format: RowFormatOption

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$sql) on \(\.$database)") {
            \.$format
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog & ShowsSnippetView {
        let sql = sql
        let format = format.format
        let result = try await IntentDatabase.open(database.id) { opened in
            let prepared = try await opened.prepare(sql, name: "Query")
            return try await opened.result(
                of: BrowseQuery(prepared.description), description: prepared.description, name: "Query", format: format)
        }
        return .result(value: result.file, dialog: result.dialog, view: RowsSnippetView(result: result))
    }
}

struct RunSavedQueryIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Saved Query"
    static let description = IntentDescription(
        "Runs a query saved with a database in Tablet and returns its rows as a file.", resultValueName: "Rows")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Query")
    var query: SavedQueryEntity

    @Parameter(title: "Format", default: .csv)
    var format: RowFormatOption

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$query)") {
            \.$format
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog & ShowsSnippetView {
        let sql = query.sql
        let name = query.name
        let format = format.format
        let result = try await IntentDatabase.open(query.databaseID) { opened in
            let prepared = try await opened.prepare(sql, name: name)
            return try await opened.result(
                of: BrowseQuery(prepared.description), description: prepared.description, name: name, format: format)
        }
        return .result(value: result.file, dialog: result.dialog, view: RowsSnippetView(result: result))
    }
}

struct GetSchemaIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Database Schema"
    static let description = IntentDescription(
        "Returns the CREATE statements of a database’s tables and views, with the model’s names for a Core Data store. Use it to write SQL for Run SQL.",
        resultValueName: "Schema")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Database")
    var database: DatabaseEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Get the schema of \(\.$database)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let schema = try await IntentDatabase.open(database.id) { opened in
            try await opened.schemaText(characterLimit: 100_000)
        }
        return .result(value: schema)
    }
}
