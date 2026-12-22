import GRDB

/// Counters SQLite keeps for an open connection, which change when someone else changes the
/// database. Compare two readings from the same connection; readings from different connections
/// aren't comparable.
public struct DatabaseVersion: Hashable, Sendable {
    /// `PRAGMA data_version`: changes when another connection, in this process or another,
    /// commits to the database.
    public var data: Int
    /// `PRAGMA schema_version`: changes when a table, view, index or trigger is created, altered
    /// or dropped.
    public var schema: Int

    public init(data: Int, schema: Int) {
        self.data = data
        self.schema = schema
    }
}

extension SQLiteDatabase {
    /// This connection's ``DatabaseVersion``. Cheap: reads page 1 of the file, and in WAL mode
    /// the shared-memory index. In immutable mode it never changes, because SQLite assumes the
    /// file doesn't.
    public func version() async throws -> DatabaseVersion {
        try await read { db in
            DatabaseVersion(
                data: try Int.fetchOne(db, sql: "PRAGMA data_version") ?? 0,
                schema: try Int.fetchOne(db, sql: "PRAGMA schema_version") ?? 0
            )
        }
    }
}
