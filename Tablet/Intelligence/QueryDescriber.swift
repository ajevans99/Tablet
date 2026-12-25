import Foundation
import FoundationModels

/// Names and explains queries.
nonisolated enum QueryDescriber {
    @Generable
    struct Title {
        @Guide(description: "A title of two to five words that says what the rows are, such as Orders by Month.")
        var title: String
    }

    @Generable
    struct Explanation {
        @Guide(description: "One to three short sentences that say what the rows are, for someone who doesn’t know SQL.")
        var explanation: String
    }

    /// A short title for a query, from its SQL and, if it was described, the description.
    static func title(for sql: String, request: String? = nil) async throws -> String? {
        let session = Intelligence.session(
            instructions: """
                You title database queries, as a person would label a list. Say what the rows are. Use title \
                case and plain words, without quotation marks or the words query, SQL, select, table or data.
                """)
        let prompt = (request.map { "Asked for: \($0)\n" } ?? "") + "SQL: \(sql.prefix(3_000))"
        let title = try await session.respond(
            to: prompt, generating: Title.self, options: Intelligence.options(maximumTokens: 40)
        ).content.title
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return trimmed.isEmpty || trimmed.count > 50 || trimmed.contains(where: \.isNewline) ? nil : trimmed
    }

    /// Whether `sql` is a statement the model describes well: one that selects rows.
    static func canDescribe(_ sql: String) -> Bool {
        sql.firstMatch(of: #/(?i)^\s*(?:SELECT|WITH|VALUES)\b/#) != nil
    }

    /// What a statement does in plain words, given the names of the columns it returns. Each
    /// element is the whole text so far.
    static func explanation(of sql: String, columns: [String]) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let session = Intelligence.session(instructions: explanationInstructions)
                    let prompt = "SQL: \(sql.prefix(6_000))\nColumns: \(columns.prefix(40).joined(separator: ", "))"
                    let stream = session.streamResponse(
                        to: prompt, generating: Explanation.self, options: Intelligence.options(maximumTokens: 200))
                    for try await partial in stream {
                        if let text = partial.content.explanation { continuation.yield(text) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static let explanationInstructions = """
        Explain what a SQLite statement returns to someone who doesn’t know SQL, in one to three short \
        sentences. Mention only what the statement says. If it has no ORDER BY, say nothing about order.

        SQL: SELECT * FROM albums WHERE label IS NULL
        Columns: id, title, artist_id, label
        Albums that have no label, with every column.

        SQL: SELECT artists.name, sum(sales.copies * sales.price) AS total FROM sales JOIN albums ON albums.id = \
        sales.album_id JOIN artists ON artists.id = albums.artist_id GROUP BY artists.id ORDER BY total DESC LIMIT 10
        Columns: name, total
        The ten artists whose albums earned the most. Each row is one artist, with the total of copies times \
        price for all of their sales. The highest total comes first.

        SQL: SELECT strftime('%Y', added_on) AS year, count(*) AS n FROM albums GROUP BY year HAVING n > 5
        Columns: year, n
        How many albums were added each year, for years with more than five.
        """
}
