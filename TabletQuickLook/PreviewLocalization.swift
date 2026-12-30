import Foundation
import SQLiteCore

/// Localize in the extension's main bundle, not the containing app or SQLiteCore.
enum PreviewLocalization {
    static func text(_ phrase: DatabasePreview.Phrase) -> String {
        switch phrase {
        case .missingWAL:
            String(localized: "Recent changes may be missing because Quick Look couldn’t read the write-ahead log.")
        case .noTables: String(localized: "No tables.")
        case .name: String(localized: "Name")
        case .rows: String(localized: "Rows")
        case .columns: String(localized: "Columns")
        case .noRows: String(localized: "No rows.")
        case .database: String(localized: "SQLite database")
        case .view: String(localized: "view")
        case .virtualTable: String(localized: "virtual table")
        case .omittedTables(let count): String(localized: "\(count) more not shown.")
        case .approximateRows(let count): String(localized: "about \(count)")
        case .firstRows(let shown, let total): String(localized: "the first \(shown) of \(total) rows")
        case .shownColumns(let shown, let total): String(localized: "\(shown) of \(total) columns")
        case .showing(let detail): String(localized: "Showing \(detail).")
        case .showingBoth(let first, let second): String(localized: "Showing \(first) and \(second).")
        case .coreDataStore(let count):
            count == 1 ? String(localized: "Core Data store, 1 entity") : String(localized: "Core Data store, \(count.formatted()) entities")
        case .tableCount(let count):
            count == 1 ? String(localized: "1 table") : String(localized: "\(count.formatted()) tables")
        case .viewCount(let count):
            count == 1 ? String(localized: "1 view") : String(localized: "\(count.formatted()) views")
        case .userVersion(let version):
            String(localized: "user version \(String(version))")
        }
    }
}
