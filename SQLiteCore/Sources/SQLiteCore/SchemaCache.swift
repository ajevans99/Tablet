import GRDB
import Synchronization
import os

/// What a database's connections read once for each version of its schema, shared by all of
/// them: the Core Data model and table descriptions. Read again when the schema changes.
final class SchemaCache: Sendable {
    private struct Entry {
        var schemaVersion: Int
        var coreData: CoreDataStore?
        var descriptions: [TableSummary: TableDescription] = [:]
    }

    private let state = Mutex<Entry?>(nil)
    private static let logger = Logger(subsystem: "io.github.ajevans99.Tablet", category: "CoreData")

    /// The database's Core Data model, or `nil` for a database Core Data didn't make.
    func coreDataStore(_ db: Database) throws -> CoreDataStore? {
        try current(db).coreData
    }

    func describe(_ db: Database, _ summary: TableSummary) throws -> TableDescription {
        let (version, coreData) = try current(db)
        // The schema version covers only the main database.
        guard summary.ref.schema == "main", summary.ref.subquery == nil else {
            return try SchemaIntrospection.describe(db, summary, coreData: coreData)
        }
        // Look up and insert under the lock, never through a copy of the entry: a copy would
        // make each insert copy the whole dictionary.
        if let cached = state.withLock({ $0?.schemaVersion == version ? $0?.descriptions[summary] : nil }) {
            return cached
        }
        let description = try SchemaIntrospection.describe(db, summary, coreData: coreData)
        state.withLock { current in
            if current?.schemaVersion == version { current?.descriptions[summary] = description }
        }
        return description
    }

    private func current(_ db: Database) throws -> (schemaVersion: Int, coreData: CoreDataStore?) {
        let version = try Int.fetchOne(db, sql: "PRAGMA main.schema_version") ?? 0
        if let cached = state.withLock({ $0.map { ($0.schemaVersion, $0.coreData) } }), cached.0 == version {
            return cached
        }
        let coreData: CoreDataStore?
        do {
            coreData = try CoreDataStore.read(db)
        } catch let error as DatabaseError where error.resultCode == .SQLITE_INTERRUPT {
            throw error
        } catch {
            // A store Core Data's own conventions don't describe is shown as plain SQLite.
            Self.logger.error("Couldn't read the Core Data model: \(error.localizedDescription, privacy: .public)")
            coreData = nil
        }
        state.withLock { $0 = Entry(schemaVersion: version, coreData: coreData) }
        return (version, coreData)
    }
}
