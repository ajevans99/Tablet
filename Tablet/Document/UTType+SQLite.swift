import UniformTypeIdentifiers

extension UTType {
    /// Imported in Info.plist: macOS doesn't declare a type for SQLite files.
    nonisolated static let sqliteDatabase = UTType(importedAs: "org.sqlite.sqlite3", conformingTo: .database)
}
