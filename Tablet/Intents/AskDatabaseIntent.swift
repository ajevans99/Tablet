import AppIntents
import Foundation
import SQLiteCore
import SwiftUI

struct AskDatabaseIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask About Database"
    static let description = IntentDescription(
        "Answers a question about a database. Apple Intelligence writes a read-only SQL query on your device, and Tablet runs it.",
        resultValueName: "Rows")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Database")
    var database: DatabaseEntity

    @Parameter(title: "Question", requestValueDialog: "What do you want to know?")
    var question: String

    static var parameterSummary: some ParameterSummary {
        Summary("Ask \(\.$database) \(\.$question)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog & ShowsSnippetView {
        if let message = Intelligence.unavailableMessage { throw IntentError(message) }
        let question = question
        let (result, sql) = try await IntentDatabase.open(database.id) { opened in
            let prepared: PreparedQuery
            do {
                let writer = QueryWriter(database: opened.database, schema: opened.opened.schema, coreData: opened.opened.coreData)
                prepared = try await opened.prepare(try await writer.statement(for: question), name: "Answer")
            } catch let error where !(error is IntentError) && !(error is CancellationError) {
                throw IntentError(IntelligenceError(error).message)
            }
            let result = try await opened.result(
                of: BrowseQuery(prepared.description), description: prepared.description, name: "Answer", format: .csv)
            return (result, SQLFormatter.format(prepared.statement))
        }
        return .result(value: result.file, dialog: result.dialog, view: RowsSnippetView(result: result, sql: sql))
    }
}
