import Foundation
import FoundationModels
import SQLiteCore

/// A statement the on-device model writes for a request.
@Generable
nonisolated struct SQLProposal {
    @Guide(description: "One read-only SQLite SELECT statement that answers the question, using only the tables and columns listed.")
    var sql: String
}

/// Writes a `SELECT` statement from a description of the rows someone wants.
nonisolated struct QueryWriter {
    private static let attempts = 3

    let database: SQLiteDatabase
    let schema: DatabaseSchema
    let coreData: CoreDataStore?

    /// Writes a statement for `request`, or changes `current` as it asks. SQLite has checked the
    /// statement: it only reads, and every name in it exists. It can still answer a different
    /// question than the one asked, so show it.
    func statement(for request: String, changing current: String? = nil) async throws -> String {
        let summaries = (schema.tables + schema.views).filter { summary in
            !summary.isSystem && coreData?.table(for: summary)?.kind != .system
        }
        let tables = try await SchemaPrompt(
            summaries, for: request + " " + (current ?? ""), coreData: coreData, in: database,
            characterLimit: Intelligence.schemaCharacterLimit)
        let instructions = Self.instructions(tables, isChange: current != nil)
        let check = JoinCheck(tables: tables.tables)
        let question = current.map { "Change this statement: \($0)\nThe change: \(request)" } ?? request
        var prompt = question
        var fallback: String?
        var refusal: LanguageModelError?
        for attempt in 0..<Self.attempts {
            try Task.checkCancellation()
            let sql: String
            do {
                let proposal = try await Intelligence.session(instructions: instructions)
                    .respond(to: prompt, generating: SQLProposal.self, options: Intelligence.options(attempt: attempt, maximumTokens: 300))
                sql = tables.quotingNames(in: proposal.content.sql)
            } catch {
                guard IntelligenceError.isWorthRetrying(error) else { throw error }
                refusal = error as? LanguageModelError
                prompt = question
                continue
            }
            do {
                let statement = try await database.describeQuery(sql, name: "Query").statement
                guard let problem = check.problem(in: statement) else { return statement }
                if case .unusedTable = problem { fallback = fallback ?? statement }
                prompt = Self.correction(of: statement, problem.message, question: question)
            } catch let error as SQLiteCoreError {
                // A statement that was cut short teaches nothing; any other is worth correcting.
                let isCutShort = sql.trimmingCharacters(in: .whitespacesAndNewlines).count < 12
                prompt = isCutShort ? question : Self.correction(of: sql, error.localizedDescription, question: question)
            }
        }
        if let fallback { return fallback }
        if let refusal { throw refusal }
        throw IntelligenceError("Apple Intelligence couldn’t write a query for that. Try saying it another way.")
    }

    private static func correction(of statement: String, _ problem: String, question: String) -> String {
        "\(question)\n\nThis statement is wrong: \(statement)\n\(problem)"
    }

    private static func instructions(_ schema: SchemaPrompt, isChange: Bool) -> String {
        """
        You write SQLite queries that answer questions about a database. Write one read-only SELECT \
        statement, using only the tables and columns below. Write every column as table.column. Join \
        tables only through the links shown, and use as few tables as you can. Leave out conditions the \
        question doesn’t ask for. \
        \(isChange ? "When you change a statement, keep everything else in it, including its conditions. " : "")\
        \(schema.hasCoreDataDates ? coreDataRule : "")Today is \(Date.now.formatted(.iso8601.year().month().day())).

        \(schema.text)

        Examples:
        \(isChange ? changeExamples : schema.examples)
        """
    }

    /// Changes to statements about a different database of albums. Examples of whole statements
    /// about this one pull the model away from the statement it's changing.
    private static let changeExamples = """
        Change this statement: SELECT * FROM albums WHERE albums.label = 'Verve'
        The change: only 1959
        SELECT * FROM albums WHERE albums.label = 'Verve' AND strftime('%Y', albums.released) = '1959'

        Change this statement: SELECT albums.title FROM albums ORDER BY albums.minutes DESC
        The change: just the first 5
        SELECT albums.title FROM albums ORDER BY albums.minutes DESC LIMIT 5

        Change this statement: SELECT albums.title, albums.price FROM albums WHERE albums.price > 10
        The change: with the artist
        SELECT albums.title, albums.price, artists.name FROM albums JOIN artists ON artists.id = albums.artist_id \
        WHERE albums.price > 10
        """

    private static let coreDataRule =
        "Write a date in seconds since 2001-01-01 as datetime(column + 978307200, 'unixepoch') to show it or compare it with a "
        + "date. "
}
