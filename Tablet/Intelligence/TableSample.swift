import Foundation
import GRDB
import SQLiteCore

/// What a table's first rows show about its columns, for describing it to a language model.
nonisolated struct TableSample {
    /// How many rows to read, and the longest text worth showing.
    private static let rowCount = 50
    private static let longestText = 30

    /// A few short values of each text column, by name. When only a few values repeat, as in a
    /// status, it has all of them.
    private(set) var texts: [String: [String]] = [:]
    /// A typical value of each column that measures something, by name: not a key or a flag.
    private(set) var numbers: [String: String] = [:]
    /// The year of a value of each column that holds dates, by name.
    private(set) var years: [String: String] = [:]
    /// Text columns whose values repeat, such as a status.
    private(set) var categories: Set<String> = []

    /// - Parameter coreDataDates: Columns that hold a Core Data date, in seconds since 2001.
    init(of table: TableDescription, in database: SQLiteDatabase, coreDataDates: Set<String> = []) async {
        // A view can take a long time to produce its first row.
        guard table.summary.kind != .view else { return }
        let query = BrowseQuery(table)
        guard let rows = try? await database.fetchValues(query, at: (0..<Self.rowCount).map(RowLocator.position)) else { return }
        let keys = Set(table.foreignKeys.flatMap(\.originColumns).map { $0.lowercased() })
        for (index, name) in query.columns.enumerated() {
            let isKey = keys.contains(name.lowercased()) || table.columns.contains { $0.name == name && $0.primaryKeyPosition > 0 }
            var texts: [String] = []
            var numbers: [Double] = []
            var count = 0
            for row in rows {
                switch row[index].storage {
                case .string(let text) where !text.isEmpty && text.count <= Self.longestText && !text.contains(where: \.isNewline):
                    count += 1
                    if !texts.contains(text) { texts.append(text) }
                case .int64(let integer): numbers.append(Double(integer))
                case .double(let real): numbers.append(real)
                default: break
                }
            }
            if let first = texts.first, let year = first.firstMatch(of: #/^(\d{4})-\d{2}(?:-\d{2}|$)/#) {
                years[name] = String(year.output.1)
            } else if texts.count <= 6, count > texts.count {
                categories.insert(name)
            }
            if !texts.isEmpty { self.texts[name] = Array(texts.prefix(categories.contains(name) ? 6 : 2)) }
            if coreDataDates.contains(name) {
                if let date = numbers.last { years[name] = Date(timeIntervalSinceReferenceDate: date).formatted(.iso8601.year()) }
            } else if !isKey, Set(numbers).count > 2 {
                let typical = numbers.sorted()[numbers.count / 2]
                self.numbers[name] = typical == typical.rounded() ? String(Int64(clamping: Int(typical))) : String(typical)
            }
        }
    }

    /// The table's column that names a row to people: its first text column with varied values.
    func label(of table: TableDescription) -> String? {
        let candidates = table.columns.map(\.name).filter { texts[$0] != nil && years[$0] == nil && !categories.contains($0) }
        return candidates.first { $0.localizedCaseInsensitiveContains("name") || $0.localizedCaseInsensitiveContains("title") }
            ?? candidates.first
    }
}
