import Foundation
import SQLiteCore

/// What the app shows of a Core Data or SwiftData store's model: entity and property names in
/// place of `ZAUTHOR` and `ZFIRSTNAME`, entity numbers as names, and dates counted from 2001.
nonisolated extension CoreDataStore {
    /// The Core Data table `summary` is, if it's one.
    func table(for summary: TableSummary) -> Table? {
        guard summary.kind == .table, summary.ref.schema == "main", summary.ref.subquery == nil else { return nil }
        return table(named: summary.name)
    }

    /// The entity's name for a table that holds one, `Author.books` for a join table.
    func title(of summary: TableSummary) -> String? {
        guard let table = table(for: summary), table.title != table.name else { return nil }
        return table.title
    }

    /// The entity names `Z_ENT` stores, by number.
    var entityNames: [Int64: String] {
        Dictionary(entities.values.map { (Int64($0.id), $0.name) }, uniquingKeysWith: { first, _ in first })
    }
}

nonisolated extension DatabaseSchema {
    /// The table a window shows first: the first entity of a Core Data store (by name, not one
    /// of Core Data's own tables), or else the first table or view.
    func firstShown(coreData: CoreDataStore?) -> TableSummary? {
        if let coreData {
            let entities = tables.filter { coreData.table(for: $0)?.kind == .entity }
            if let first = entities.min(by: {
                (coreData.title(of: $0) ?? $0.name).localizedStandardCompare(coreData.title(of: $1) ?? $1.name) == .orderedAscending
            }) {
                return first
            }
        }
        return tables.first ?? views.first
    }
}

nonisolated extension GridColumn {
    /// How a Core Data column shows: its property's name, and its values as dates, entity names,
    /// checkboxes or UUIDs.
    mutating func adopt(_ column: CoreDataStore.Column, of store: CoreDataStore) {
        title = column.name
        switch column.role {
        case .primaryKey:
            note = "Core Data’s primary key for the row, unique within this table."
        case .entity:
            display = .entityName(store.entityNames)
            note = "Core Data stores the row’s entity as a number (Z_ENT). Tablet shows its name."
        case .version:
            note = "How many times Core Data has saved the row (Z_OPT), used for optimistic locking."
        case .attribute(let type):
            switch type {
            case .date:
                display = .referenceDate
                presentation = .date
                note = "A date stored as seconds since January 1, 2001, shown in your time zone."
            case .boolean:
                presentation = .boolean
            case .uuid:
                display = .uuid
            default:
                break
            }
            if let entity = column.entity { note = [note, "Attribute of \(entity)."].compactMap(\.self).joined(separator: " ") }
        case .toOne(let table):
            let destination = store.tables[table]?.title ?? table
            note = "Relationship\(column.entity.map { " of \($0)" } ?? ""). Holds the Z_PK of a row in \(destination)."
        case .toOneEntity:
            display = .entityName(store.entityNames)
            note = "The entity of the row that the adjacent relationship refers to. Tablet shows its name."
        case .order:
            note = "The row’s position in an ordered relationship."
        case .joinKey(let table):
            note = "The Z_PK of a row in \(store.tables[table]?.title ?? table)."
        }
    }
}
