import Foundation
import SQLiteCore

/// Translates presentation wrappers only. The SQLiteCore error model, SQLite's own
/// message and result code, SQL names and diagnostic/telemetry paths stay untouched.
nonisolated enum DisplayError {
    static func text(_ error: any Error) -> String {
        guard let error = error as? SQLiteCoreError else { return error.localizedDescription }
        switch error {
        case .notADatabase:
            return String(localized: "The file isn’t a SQLite database.")
        case .cannotRead(let url, let underlying):
            return String(localized: "“\(url.lastPathComponent)” couldn’t be read. \(underlying)")
        case .unknownTable(let name):
            return String(localized: "The table “\(name)” no longer exists.")
        case .unknownColumn(let name):
            return String(localized: "There’s no column named “\(name)”.")
        case .corrupt(let message):
            return String(localized: "The database is damaged (\(message)).")
        case .cannotOpen(let message):
            return String(localized: "SQLite couldn’t open a file the database needs (\(message)).")
        case .accessDenied(let message):
            return String(localized: "Tablet doesn’t have permission to open a file the database needs (\(message)).")
        case .busy(let message):
            return String(localized: "Another app is using the database (\(message)).")
        case .missingModule(let module):
            return String(localized: "This table needs the SQLite module “\(module)”, which the version of SQLite in macOS doesn’t include.")
        case .cannotWrite(let url, let underlying):
            return String(localized: "“\(url.lastPathComponent)” couldn’t be saved. \(underlying)")
        case .sqlite(_, let message):
            return String(localized: "SQLite error: \(message).")
        case .emptyQuery:
            return String(localized: "There’s no statement to run.")
        case .multipleStatements:
            return String(localized: "Run one statement at a time. Select it, or click in it, and try again.")
        case .notReadOnly(let keyword):
            return keyword.isEmpty
                ? String(localized: "Tablet opens databases read-only, so it can’t run this statement.")
                : String(localized: "Tablet opens databases read-only, so it can’t run \(keyword) statements.")
        case .noRows(let keyword):
            return keyword.isEmpty
                ? String(localized: "This statement doesn’t return rows. Tablet runs SELECT, WITH, VALUES, PRAGMA, and EXPLAIN statements.")
                : String(localized: "\(keyword) statements don’t return rows. Tablet runs SELECT, WITH, VALUES, PRAGMA, and EXPLAIN statements.")
        case .pragmaUnavailable(let name, let reason):
            return String(localized: "Tablet can’t run PRAGMA \(name): \(reason)")
        }
    }
}
