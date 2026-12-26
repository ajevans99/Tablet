import Foundation
import SQLiteCore

/// Finds joins that SQLite accepts but a database's foreign keys show are wrong, as language
/// models write them: `owners.id = visits.pet_id`, or a join with a table that nothing uses.
nonisolated struct JoinCheck {
    enum Problem: Equatable {
        /// The rows would be wrong.
        case wrongLink(String)
        /// The join could repeat or drop rows, for nothing.
        case unusedTable(String)

        /// What to tell the model.
        var message: String {
            switch self {
            case .wrongLink(let message): message
            case .unusedTable(let table): "The statement doesn’t need \(table). Leave it out."
            }
        }
    }

    let tables: [TableDescription]

    func problem(in statement: String) -> Problem? {
        let aliases = Self.aliases(in: statement)
        return wrongLink(in: statement, aliases: aliases) ?? unusedTable(in: statement, aliases: aliases)
    }

    /// The tables a statement reads, by lowercased name and by alias: `FROM orders o` maps
    /// both `orders` and `o` to `orders`.
    private static func aliases(in statement: String) -> [String: String] {
        let pattern =
            #/(?i)\b(?:FROM|JOIN)\s+("(?:[^"]|"")+"|\[[^\]]+\]|`[^`]+`|[A-Za-z_][A-Za-z0-9_$]*)(?:\s+(?:AS\s+)?([A-Za-z_][A-Za-z0-9_$]*))?/#
        var result: [String: String] = [:]
        for match in statement.matches(of: pattern) {
            var table = String(match.output.1)
            if let first = table.first, "\"[`".contains(first) {
                table = String(table.dropFirst().dropLast()).replacing("\"\"", with: "\"")
            }
            result[table.lowercased()] = table
            if let alias = match.output.2.map(String.init), !SQLToken.keywords.contains(alias.uppercased()) {
                result[alias.lowercased()] = table
            }
        }
        return result
    }

    private func table(_ name: String, _ aliases: [String: String]) -> TableDescription? {
        guard let table = aliases[Self.unquoted(name).lowercased()] else { return nil }
        return tables.first { $0.ref.name.isSameSQLName(as: table) }
    }

    private static func unquoted(_ name: some StringProtocol) -> String {
        name.hasPrefix("\"") ? String(name.dropFirst().dropLast()).replacing("\"\"", with: "\"") : String(name)
    }

    private func wrongLink(in statement: String, aliases: [String: String]) -> Problem? {
        let comparison = #/([A-Za-z_]\w*|"[^"]+")\.([A-Za-z_]\w*|"[^"]+")\s*=\s*([A-Za-z_]\w*|"[^"]+")\.([A-Za-z_]\w*|"[^"]+")/#
        for match in statement.matches(of: comparison) {
            guard let left = table(String(match.output.1), aliases), let right = table(String(match.output.3), aliases),
                left.ref != right.ref
            else { continue }
            let leftColumn = Self.unquoted(match.output.2)
            let rightColumn = Self.unquoted(match.output.4)
            if let message = mismatch(left, leftColumn, right) ?? mismatch(right, rightColumn, left) { return .wrongLink(message) }
        }
        return nil
    }

    /// Why comparing `table`'s `column` with a column of `other` is wrong: it's a foreign key to a
    /// different table.
    private func mismatch(_ table: TableDescription, _ column: String, _ other: TableDescription) -> String? {
        let keys = table.foreignKeys.filter { $0.originColumns.contains { $0.isSameSQLName(as: column) } }
        guard let key = keys.first, !keys.contains(where: { $0.destinationTable.isSameSQLName(as: other.ref.name) }),
            // Two keys to the same row, such as `visits.pet_id = photos.pet_id`, are a fair join.
            !other.foreignKeys.contains(where: { $0.destinationTable.isSameSQLName(as: key.destinationTable) })
        else { return nil }
        return "\(table.ref.name).\(column) links to \(key.destinationTable), not to \(other.ref.name)."
    }

    private func unusedTable(in statement: String, aliases: [String: String]) -> Problem? {
        let join =
            #/(?i)\bJOIN\s+([A-Za-z_]\w*|"[^"]+")(?:\s+(?:AS\s+)?(?!ON\b|USING\b)([A-Za-z_]\w*))?\s+ON\s+(.*?)(?=\b(?:LEFT|INNER|CROSS|JOIN|WHERE|GROUP|ORDER|HAVING|LIMIT|UNION)\b|\)|$)/#
            .dotMatchesNewlines()
        guard statement.firstMatch(of: #/(?i)\bSELECT\s+(?:DISTINCT\s+)?\*/#) == nil else { return nil }
        for match in statement.matches(of: join) {
            let name = Self.unquoted(match.output.2 ?? match.output.1)
            guard let table = table(name, aliases) else { continue }
            var rest = statement
            rest.removeSubrange(match.range)
            let isQualified = rest.contains("\(name).") || rest.contains("\(name.sqlIdentifier).")
            let isBare = table.columns.contains { column in
                rest.ranges(of: column.name).contains { range in
                    let before = rest[..<range.lowerBound].last
                    return before != "." && before?.isLetter != true && before != "_"
                }
            }
            if !isQualified, !isBare { return .unusedTable(table.ref.name) }
        }
        return nil
    }
}
