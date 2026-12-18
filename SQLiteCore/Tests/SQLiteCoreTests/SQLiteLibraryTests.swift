import Foundation
import GRDB
import Testing

/// Facts about the SQLite library Tablet links, which comes with macOS and varies by OS version
/// (docs/decisions/0001-sqlite-library.md). Nothing here may depend on optional modules.
@Suite struct SQLiteLibraryTests {
    /// Prints the library's version, compile options and modules, so CI logs record what each
    /// macOS version provides. Lines start with `SQLITE_LIBRARY` for grepping.
    @Test func reportsTheLinkedLibrary() throws {
        let queue = try DatabaseQueue()
        let (version, sourceID, options, modules) = try queue.read { db in
            (
                try String.fetchOne(db, sql: "SELECT sqlite_version()") ?? "?",
                try String.fetchOne(db, sql: "SELECT sqlite_source_id()") ?? "?",
                try String.fetchAll(db, sql: "PRAGMA compile_options"),
                try String.fetchAll(db, sql: "SELECT name FROM pragma_module_list ORDER BY name")
            )
        }
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        print("SQLITE_LIBRARY macOS: \(os)")
        print("SQLITE_LIBRARY version: \(version) (\(sourceID))")
        print("SQLITE_LIBRARY compile options: \(options.joined(separator: " "))")
        print("SQLITE_LIBRARY modules: \(modules.joined(separator: " "))")
        #expect(!modules.isEmpty)
    }
}
