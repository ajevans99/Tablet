import Foundation

/// Puts each clause of a statement on its own line, for SQL that arrives on one.
nonisolated enum SQLFormatter {
    private static let clauses = [
        "FROM", "WHERE", "GROUP BY", "HAVING", "ORDER BY", "LIMIT", "UNION ALL", "UNION", "INTERSECT", "EXCEPT",
        "LEFT OUTER JOIN", "LEFT JOIN", "INNER JOIN", "CROSS JOIN", "FULL JOIN", "RIGHT JOIN", "JOIN",
    ]

    /// Breaks lines before clauses, outside parentheses and quotes. A statement that already has
    /// lines, or a comment, is left as it is.
    static func format(_ sql: String) -> String {
        let sql = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sql.contains(where: \.isNewline), !sql.contains("--"), !sql.contains("/*") else { return sql }
        var result = ""
        var depth = 0
        var quote: Character?
        var index = sql.startIndex
        while index < sql.endIndex {
            let character = sql[index]
            if let open = quote {
                if character == open { quote = nil }
            } else {
                switch character {
                case "'", "\"", "`": quote = character
                case "[": quote = "]"
                case "(": depth += 1
                case ")": depth -= 1
                case " " where depth == 0:
                    let rest = sql[sql.index(after: index)...]
                    if clauses.contains(where: { startsWithClause(rest, $0) }) {
                        result.append("\n")
                        index = sql.index(after: index)
                        // The whole clause, so that the JOIN in LEFT JOIN doesn't break again.
                        if let clause = clauses.first(where: { startsWithClause(rest, $0) }) {
                            let end = sql.index(index, offsetBy: clause.count)
                            result += sql[index..<end]
                            index = end
                        }
                        continue
                    }
                default: break
                }
            }
            result.append(character)
            index = sql.index(after: index)
        }
        return result
    }

    private static func startsWithClause(_ text: Substring, _ clause: String) -> Bool {
        guard text.count > clause.count, text.prefix(clause.count).uppercased() == clause else { return false }
        return text[text.index(text.startIndex, offsetBy: clause.count)] == " "
    }
}
