public import Foundation
import GRDB

/// The errors SQLiteCore throws.
///
/// Every throwing API in SQLiteCore throws either a `SQLiteCoreError` or, when the work was
/// cancelled, a `CancellationError`. GRDB's `DatabaseError` never escapes the package, so callers
/// don't import GRDB to classify failures. See `docs/decisions/0003-cancellation-and-errors.md`.
public enum SQLiteCoreError: Error, Sendable, Hashable, LocalizedError {
    /// The file doesn't start with the SQLite header, or SQLite rejected it (`SQLITE_NOTADB`).
    case notADatabase
    /// The file couldn't be read before SQLite was involved.
    case cannotRead(url: URL, underlying: String)
    /// The table or view no longer exists.
    case unknownTable(String)
    /// A query names a column the table or view doesn't have.
    case unknownColumn(String)
    /// SQLite found a damaged page (`SQLITE_CORRUPT`). Other tables, or other rows of the same
    /// table, may still be readable.
    case corrupt(message: String)
    /// SQLite couldn't open a file it needs (`SQLITE_CANTOPEN`). For a WAL database this is
    /// usually a missing `-shm` that a read-only connection isn't allowed to create.
    case cannotOpen(message: String)
    /// Access to a file was refused (`SQLITE_AUTH`, `SQLITE_PERM`). Inside the App Sandbox this
    /// is usually a `-wal` or `-shm` sidecar the app wasn't granted.
    case accessDenied(message: String)
    /// Another connection holds a conflicting lock (`SQLITE_BUSY`, `SQLITE_LOCKED`).
    case busy(message: String)
    /// A virtual table needs a module that macOS's SQLite doesn't include, such as sqlite-vec's
    /// `vec0` (see `docs/decisions/0001-sqlite-library.md`). Its definition is still readable
    /// with ``SQLiteDatabase/structure(of:)``.
    case missingModule(String)
    /// An export couldn't write its file.
    case cannotWrite(url: URL, underlying: String)
    /// Any other SQLite failure, with SQLite's primary result code and message. For example
    /// "no such table: main.gone" for a view that references a dropped table.
    case sqlite(code: Int32, message: String)
    /// A query to run has no statement, only whitespace or comments.
    case emptyQuery
    /// A query to run has more than one statement.
    case multipleStatements
    /// A query would change the database. The payload is its first keyword, such as `DELETE`, or
    /// empty if Tablet couldn't find one.
    case notReadOnly(String)
    /// A query doesn't return rows (`BEGIN`, `ATTACH`, `ANALYZE`). The payload is its first keyword,
    /// or empty.
    case noRows(String)
    /// A `PRAGMA` that sets something, or has no table-valued form to read it with.
    case pragmaUnavailable(name: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .notADatabase:
            "The file isn’t a SQLite database."
        case .cannotRead(let url, let underlying):
            "“\(url.lastPathComponent)” couldn’t be read. \(underlying)"
        case .unknownTable(let name):
            "The table “\(name)” no longer exists."
        case .unknownColumn(let name):
            "There’s no column named “\(name)”."
        case .corrupt(let message):
            "The database is damaged (\(message))."
        case .cannotOpen(let message):
            "SQLite couldn’t open a file the database needs (\(message))."
        case .accessDenied(let message):
            "Tablet doesn’t have permission to open a file the database needs (\(message))."
        case .busy(let message):
            "Another app is using the database (\(message))."
        case .missingModule(let module):
            "This table needs the SQLite module “\(module)”, which the version of SQLite in macOS doesn’t include."
        case .cannotWrite(let url, let underlying):
            "“\(url.lastPathComponent)” couldn’t be saved. \(underlying)"
        case .sqlite(_, let message):
            "SQLite error: \(message)."
        case .emptyQuery:
            "There’s no statement to run."
        case .multipleStatements:
            "Run one statement at a time. Select it, or click in it, and try again."
        case .notReadOnly(let keyword):
            keyword.isEmpty
                ? "Tablet opens databases read-only, so it can’t run this statement."
                : "Tablet opens databases read-only, so it can’t run \(keyword) statements."
        case .noRows(let keyword):
            "\(keyword.isEmpty ? "This statement doesn’t" : "\(keyword) statements don’t") return rows. Tablet runs SELECT, WITH, VALUES, PRAGMA, and EXPLAIN statements."
        case .pragmaUnavailable(let name, let reason):
            "Tablet can’t run PRAGMA \(name): \(reason)"
        }
    }

    /// Translates an error raised inside SQLiteCore into the package's error model.
    ///
    /// `SQLITE_INTERRUPT` becomes `CancellationError`: it only happens when a caller cancelled the
    /// task or called ``SQLiteDatabase/interrupt()``. Errors that aren't GRDB's pass through.
    static func normalize(_ error: any Error) -> any Error {
        guard let error = error as? DatabaseError else { return error }
        let message = error.message ?? "result code \(error.extendedResultCode.rawValue)"
        switch error.resultCode {
        case .SQLITE_INTERRUPT:
            return CancellationError()
        case .SQLITE_NOTADB:
            return SQLiteCoreError.notADatabase
        case .SQLITE_CORRUPT:
            return SQLiteCoreError.corrupt(message: message)
        case .SQLITE_CANTOPEN:
            return SQLiteCoreError.cannotOpen(message: message)
        case .SQLITE_AUTH, .SQLITE_PERM:
            return SQLiteCoreError.accessDenied(message: message)
        case .SQLITE_BUSY, .SQLITE_LOCKED:
            return SQLiteCoreError.busy(message: message)
        default:
            let missingModule = "no such module: "
            if message.hasPrefix(missingModule) {
                return SQLiteCoreError.missingModule(String(message.dropFirst(missingModule.count)))
            }
            return SQLiteCoreError.sqlite(code: error.resultCode.rawValue, message: message)
        }
    }
}
