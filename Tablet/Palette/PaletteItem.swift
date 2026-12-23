import Foundation
import SQLiteCore

/// Something the command palette can jump to.
nonisolated struct PaletteItem: Identifiable, Hashable, Sendable {
    enum Kind: Sendable {
        case table, view, virtualTable, system, column
    }

    var id: String
    var kind: Kind
    var name: String
    var tableID: TableSummary.ID
    var tableName: String
    var declaredType: String = ""
    /// The name in SQL when ``name`` is a Core Data entity's or property's, still searchable.
    var sqlName: String?
    /// The same for ``tableName``.
    var sqlTableName: String?

    var symbolName: String {
        switch kind {
        case .table: "tablecells"
        case .view: "eye"
        case .virtualTable: "square.stack.3d.up"
        case .system: "gearshape"
        case .column: ColumnHeader.symbolName(for: ColumnPresentation(declaredType: declaredType))
        }
    }

    var kindName: String {
        switch kind {
        case .table: "Table"
        case .view: "View"
        case .virtualTable: "Virtual Table"
        case .system: "System Table"
        case .column: "Column"
        }
    }

    static func relation(_ table: TableSummary, coreData: CoreDataStore? = nil) -> PaletteItem {
        let kind: Kind =
            if table.isSystem { .system } else {
                switch table.kind {
                case .view, .query: .view
                case .virtual: .virtualTable
                case .table, .shadow: .table
                }
            }
        guard let title = coreData?.title(of: table) else {
            return PaletteItem(id: "t:" + table.id, kind: kind, name: table.name, tableID: table.id, tableName: table.name)
        }
        return PaletteItem(id: "t:" + table.id, kind: kind, name: title, tableID: table.id, tableName: title, sqlName: table.name)
    }

    static func column(_ column: ColumnInfo, of table: TableSummary, coreData: CoreDataStore? = nil) -> PaletteItem {
        let title = coreData?.table(for: table)?.columns[column.name]?.name
        let tableTitle = coreData?.title(of: table)
        return PaletteItem(
            id: "c:\(table.id).\(column.name)",
            kind: .column,
            name: title ?? column.name,
            tableID: table.id,
            tableName: tableTitle ?? table.name,
            declaredType: column.declaredType,
            sqlName: title == nil || title == column.name ? nil : column.name,
            sqlTableName: tableTitle == nil ? nil : table.name
        )
    }

    /// The column to focus, as SQL names it.
    var columnName: String { sqlName ?? name }
}

/// A palette result: the item and which characters of its name matched.
nonisolated struct PaletteResult: Identifiable, Sendable {
    var item: PaletteItem
    var offsets: [Int]
    var score: Int

    var id: String { item.id }
}

nonisolated enum PaletteSearch {
    static let resultLimit = 60

    /// Ranks `items` against `query`. `orders.total` searches columns of matching tables. An empty
    /// query lists tables and views in schema order.
    static func results(for query: String, in items: [PaletteItem]) -> [PaletteResult] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            return items.lazy.filter { $0.kind != .column && $0.kind != .system }.prefix(resultLimit)
                .map { PaletteResult(item: $0, offsets: [], score: 0) }
        }
        var results: [PaletteResult] = []
        if let dot = query.firstIndex(of: "."), dot != query.startIndex {
            let tablePart = String(query[..<dot])
            let columnPart = String(query[query.index(after: dot)...])
            for item in items where item.kind == .column {
                guard let table = match(tablePart, item.tableName, or: item.sqlTableName),
                    let column = match(columnPart, item.name, or: item.sqlName)
                else { continue }
                results.append(PaletteResult(item: item, offsets: column.offsets, score: table.score + column.score))
            }
        } else {
            for item in items {
                guard let match = match(query, item.name, or: item.sqlName) else { continue }
                // Tables and views first when a column has the same name; system tables last.
                let bias =
                    switch item.kind {
                    case .table, .view, .virtualTable: 50
                    case .column: 0
                    case .system: -100
                    }
                results.append(PaletteResult(item: item, offsets: match.offsets, score: match.score + bias))
            }
        }
        results.sort { $0.score != $1.score ? $0.score > $1.score : $0.item.name.count < $1.item.name.count }
        return Array(results.prefix(resultLimit))
    }

    /// A match of the shown name, or else of the SQL name (with nothing to highlight).
    private static func match(_ query: String, _ name: String, or sqlName: String?) -> (score: Int, offsets: [Int])? {
        if let match = FuzzyMatch.match(query, in: name) { return (match.score, match.offsets) }
        guard let sqlName, let match = FuzzyMatch.match(query, in: sqlName) else { return nil }
        return (match.score, [])
    }
}
