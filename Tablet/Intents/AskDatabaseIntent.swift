import AppIntents
import Foundation
import FoundationModels
import SQLiteCore
import SwiftUI

/// A statement the on-device model writes to answer a question.
@Generable
nonisolated struct SQLProposal {
    @Guide(description: "One read-only SQLite SELECT statement that answers the question, using only the tables and columns in the schema.")
    var sql: String
}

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
        let model = SystemLanguageModel.default
        if case .unavailable(let reason) = model.availability {
            throw IntentError(Self.message(for: reason))
        }
        let question = question
        let (result, sql) = try await IntentDatabase.open(database.id) { opened in
            // About three characters a token; the rest of the context holds the instructions,
            // the question and the answer.
            let schema = try await opened.schemaText(characterLimit: max(2_000, model.contextSize * 3 / 2))
            let session = LanguageModelSession(model: model, instructions: Self.instructions(schema: schema))
            var prepared: PreparedQuery
            do {
                let proposal = try await Self.propose(question, in: session)
                prepared = try await opened.prepare(proposal, name: "Answer")
            } catch let error as IntentError {
                // Give the model one chance to fix a statement SQLite rejected.
                let message = String(localized: error.localizedStringResource)
                let retry = "SQLite rejected that statement: \(message) Write a corrected statement."
                do {
                    prepared = try await opened.prepare(try await Self.propose(retry, in: session), name: "Answer")
                } catch let error as IntentError {
                    let message = String(localized: error.localizedStringResource)
                    throw IntentError("Apple Intelligence couldn’t write a query that answers this. \(message)")
                }
            }
            let result = try await opened.result(
                of: BrowseQuery(prepared.description), description: prepared.description, name: "Answer", format: .csv)
            return (result, prepared.statement)
        }
        return .result(value: result.file, dialog: result.dialog, view: RowsSnippetView(result: result, sql: sql))
    }

    private static func propose(_ prompt: String, in session: LanguageModelSession) async throws -> String {
        do {
            return try await session.respond(to: prompt, generating: SQLProposal.self).content.sql
        } catch let error as LanguageModelError {
            switch error {
            case .contextSizeExceeded:
                throw IntentError("This database’s schema is too large for Apple Intelligence. Use Run SQL instead.")
            case .unsupportedLanguageOrLocale:
                throw IntentError("Apple Intelligence doesn’t support this language yet.")
            default:
                throw IntentError("Apple Intelligence couldn’t write a query. \(error.localizedDescription)")
            }
        }
    }

    private static func instructions(schema: String) -> String {
        """
        You write SQLite queries that answer questions about a database. Write one read-only \
        SELECT statement. Use only the tables and columns in the schema below, and quote names \
        with double quotes when they aren’t plain words. Select the columns the question asks \
        about, and a name or title that identifies each row. When the question doesn’t say how \
        many rows it wants, add LIMIT 100. Always select a date noted as seconds since 2001-01-01 \
        as datetime(column + 978307200, 'unixepoch'). Today is \
        \(Date.now.formatted(.iso8601.year().month().day())). Tablet can’t change databases: if \
        the question asks to change one, write SELECT 'Tablet can’t change databases.' AS message.

        Schema:
        \(schema)
        """
    }

    private static func message(for reason: SystemLanguageModel.Availability.UnavailableReason) -> LocalizedStringResource {
        switch reason {
        case .deviceNotEligible: "This device doesn’t support Apple Intelligence."
        case .appleIntelligenceNotEnabled: "Turn on Apple Intelligence in Settings to ask questions about databases."
        case .modelNotReady: "Apple Intelligence is still getting ready. Try again later."
        @unknown default: "Apple Intelligence isn’t available."
        }
    }
}
