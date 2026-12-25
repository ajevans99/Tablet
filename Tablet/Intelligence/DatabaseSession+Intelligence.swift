import Foundation
import SQLiteCore

/// Describing, explaining and naming queries, and filtering rows by description.
extension DatabaseSession {
    /// Writes the SQL that the query's description asks for, or changes the statement at the
    /// cursor. It goes in the editor as one edit to undo, and doesn't run by itself: it can be wrong.
    func writeQuery(_ query: QueryEditor) {
        let assistant = query.assistant
        let request = assistant.request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        let original = query.sql
        let current = query.statementToChange
        let writer = QueryWriter(database: backgroundDatabase ?? database, schema: schema, coreData: coreData)
        assistant.perform { [weak self, weak query] in
            let sql = SQLFormatter.format(try await writer.statement(for: request, changing: current?.sql))
            guard let self, let query, !Task.isCancelled else { return }
            guard query.sql == original else {
                throw IntelligenceError("The SQL changed while Apple Intelligence was writing. Try again.")
            }
            query.replaceStatement(current?.range, with: sql)
            assistant.request = ""
            Platform.play(.success)
            Platform.announce(String(localized: "Query written. Check it, then run it."))
            self.nameQuery(query, statement: sql, request: request)
        }
    }

    /// Explains the statement at the cursor in the panel above it.
    func explainQuery(_ query: QueryEditor) {
        let assistant = query.assistant
        assistant.panel = .explanation
        assistant.explanation = ""
        let statement = query.statementToRun()
        let database = backgroundDatabase ?? database
        assistant.perform {
            guard QueryDescriber.canDescribe(statement) else {
                throw IntelligenceError("Apple Intelligence can explain statements that select rows.")
            }
            let columns: [String]
            do {
                columns = try await database.describeQuery(statement, name: "Query").description.columns.map(\.name)
            } catch let error as SQLiteCoreError {
                throw IntelligenceError("SQLite can’t read this statement: \(error.localizedDescription)")
            }
            for try await text in QueryDescriber.explanation(of: statement, columns: columns) {
                try Task.checkCancellation()
                assistant.explanation = text
            }
            Platform.announce(assistant.explanation)
        }
    }

    /// Gives a query that still has the name it was made with, such as Query 3, one that says
    /// what it's for.
    func nameQuery(_ query: QueryEditor, statement: String, request: String? = nil) {
        let name = query.name
        guard Intelligence.isAvailable, Self.isPlaceholder(name), QueryDescriber.canDescribe(statement) else { return }
        Task { [weak self, weak query] in
            guard let title = try? await QueryDescriber.title(for: statement, request: request), let self, let query,
                query.name == name, self.queries.contains(where: { $0.id == query.id })
            else { return }
            let names = Set(self.queries.map(\.name))
            var unique = title
            var number = 2
            while names.contains(unique) {
                unique = "\(title) \(number)"
                number += 1
            }
            query.name = unique
        }
    }

    private static func isPlaceholder(_ name: String) -> Bool { name.wholeMatch(of: #/Query \d+/#) != nil }

    /// Works out the filters and sort that a phrase describes for the rows showing.
    func describedFilters(_ phrase: String) async throws -> FilterWriter.Result {
        guard let grid else { return .init() }
        let writer = FilterWriter(
            database: backgroundDatabase ?? database, table: grid.description, titles: filterBar.titles,
            unfilterable: Set(grid.columns.filter { $0.display == .referenceDate }.map(\.name)))
        let result = try await writer.result(for: phrase)
        guard !result.isEmpty else { throw IntelligenceError("No filters match “\(phrase)”. Try naming a column.") }
        return result
    }
}
