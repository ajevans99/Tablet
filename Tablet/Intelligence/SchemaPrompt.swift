import Foundation
import SQLiteCore

/// A database's tables described for a language model: each column with its type, what it links
/// to, and a few values it holds.
nonisolated struct SchemaPrompt {
    private static let coreDataDate = "a date in seconds since 2001-01-01"

    let text: String
    let hasCoreDataDates: Bool
    /// The tables described, for checking what the model writes.
    let tables: [TableDescription]
    /// Questions about these tables, with statements that answer them.
    let examples: String

    /// Describes the tables and views that `request` is most likely about, up to `characterLimit`.
    init(
        _ summaries: [TableSummary], for request: String, coreData: CoreDataStore?, in database: SQLiteDatabase, characterLimit: Int
    ) async throws {
        let tables = try await database.describeEach(summaries)
        var described: [QueryExamples.Table] = []
        var parts: [String] = []
        var length = 0
        for table in Self.ranked(tables, for: request, coreData: coreData) {
            let entity = coreData?.table(for: table.summary)
            let dates = entity?.columns.filter { $0.value.role == .attribute(.date) }.map(\.key) ?? []
            let sample = await TableSample(of: table, in: database, coreDataDates: Set(dates))
            let part = Self.describe(table, among: tables, sample: sample, coreData: coreData)
            guard length + part.count <= characterLimit else { break }
            parts.append(part)
            let words = coreData?.title(of: table.summary) ?? table.ref.name
            described.append(
                .init(
                    description: table, sample: sample, words: words.replacing("_", with: " "),
                    titles: entity?.columns.mapValues(\.name) ?? [:], coreDataDates: Set(dates)))
            length += part.count
        }
        guard !parts.isEmpty else { throw IntelligenceError("This database’s tables are too large for Apple Intelligence to read.") }
        text = parts.joined(separator: "\n")
        hasCoreDataDates = text.contains(Self.coreDataDate)
        self.tables = described.map(\.description)
        examples = QueryExamples(described).text
    }

    private static func describe(
        _ table: TableDescription, among tables: [TableDescription], sample: TableSample, coreData: CoreDataStore?
    ) -> String {
        let name = Self.identifier(table.ref.name)
        let entity = coreData?.table(for: table.summary)
        var lines = [
            (table.summary.kind == .view ? "View " : "Table ") + name + (entity.map { ", the Core Data entity \($0.title)" } ?? "") + ":"
        ]
        for column in table.columns where column.hidden != 1 {
            var line = "  \(name).\(Self.identifier(column.name))"
            if !column.declaredType.isEmpty { line += " " + column.declaredType.lowercased() }
            if let property = entity?.columns[column.name] {
                switch property.role {
                case .attribute(.date): line += ", \(property.name), \(coreDataDate)"
                case .attribute(.boolean): line += ", \(property.name), 0 or 1"
                case .attribute, .toOne: line += ", \(property.name)"
                case .entity, .version, .toOneEntity, .order: continue
                case .primaryKey, .joinKey: break
                }
            }
            if let link = link(from: column, of: table, among: tables) {
                line += ", links to \(link)"
            } else if let values = sample.texts[column.name], !values.isEmpty {
                line += ", such as " + values.map { "'" + $0.replacing("'", with: "''") + "'" }.joined(separator: ", ")
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// The column that `column` refers to, for a foreign key of one column.
    private static func link(from column: ColumnInfo, of table: TableDescription, among tables: [TableDescription]) -> String? {
        guard
            let key = table.foreignKeys.first(where: {
                $0.originColumns.count == 1 && $0.originColumns[0].isSameSQLName(as: column.name)
            })
        else { return nil }
        let destination = tables.first { $0.ref.name.isSameSQLName(as: key.destinationTable) }
        let target =
            key.destinationColumns.first.flatMap(\.self) ?? destination?.columns.first { $0.primaryKeyPosition == 1 }?.name ?? "rowid"
        return Self.identifier(key.destinationTable) + "." + Self.identifier(target)
    }

    // MARK: Names

    /// `name` as the model reads and writes it: in brackets when SQL needs it quoted. Double quotes
    /// would have to be escaped in the model's JSON answer, which it gets wrong.
    static func identifier(_ name: String) -> String {
        let identifier = SQLCompletionCatalog.identifier(name)
        return identifier == name || name.contains("]") ? identifier : "[\(name)]"
    }

    /// `statement` with this database's names in double quotes rather than brackets.
    func quotingNames(in statement: String) -> String {
        guard statement.contains("[") else { return statement }
        let names = Set(tables.flatMap { [$0.ref.name] + $0.columns.map(\.name) })
        return statement.replacing(#/\[([^\]]+)\]/#) { match in
            let name = String(match.output.1)
            return names.contains(name) ? SQLCompletionCatalog.identifier(name) : String(match.output.0)
        }
    }

    // MARK: Ranking

    /// Tables whose names or columns the request mentions come first, with the tables they link
    /// to, so that a database too large to describe keeps the ones that matter. A view repeats
    /// what tables hold, which confuses the model, so it's left out unless the request names it.
    private static func ranked(_ tables: [TableDescription], for request: String, coreData: CoreDataStore?) -> [TableDescription] {
        let requested = words(in: request)
        var scores: [String: Int] = [:]
        var mentioned: Set<String> = []
        for table in tables {
            let entity = coreData?.table(for: table.summary)
            let names = words(in: table.ref.name + " " + (entity?.title ?? ""))
            let columns = words(in: table.columns.map { entity?.columns[$0.name]?.name ?? $0.name }.joined(separator: " "))
            let isMentioned = !names.isDisjoint(with: requested)
            if isMentioned { mentioned.insert(table.ref.name.lowercased()) }
            scores[table.ref.name] = (isMentioned ? 100 : 0) + columns.intersection(requested).count
        }
        for table in tables {
            for key in table.foreignKeys {
                let destination = key.destinationTable.lowercased()
                if mentioned.contains(destination) { scores[table.ref.name, default: 0] += 50 }
                if mentioned.contains(table.ref.name.lowercased()),
                    let linked = tables.first(where: { $0.ref.name.lowercased() == destination })
                {
                    scores[linked.ref.name, default: 0] += 50
                }
            }
        }
        let relevant = tables.filter { $0.summary.kind != .view || mentioned.contains($0.ref.name.lowercased()) }
        return (relevant.isEmpty ? tables : relevant).enumerated().sorted { first, second in
            let (a, b) = (scores[first.element.ref.name] ?? 0, scores[second.element.ref.name] ?? 0)
            return a == b ? first.offset < second.offset : a > b
        }
        .map(\.element)
    }

    /// The words of a request or a name (`order_items`, `OrderItems`), without plural endings.
    private static func words(in text: String) -> Set<String> {
        let spaced = text.replacing(/([a-z0-9])([A-Z])/) { "\($0.1) \($0.2)" }
        let words = spaced.lowercased().split { !$0.isLetter && !$0.isNumber }
        return Set(words.filter { $0.count > 2 }.map { String($0.hasSuffix("s") ? $0.dropLast() : $0) })
    }
}
