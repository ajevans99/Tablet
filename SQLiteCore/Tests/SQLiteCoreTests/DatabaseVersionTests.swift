import Foundation
import GRDB
import Testing

@testable import SQLiteCore

@Suite struct DatabaseVersionTests {
    @Test func anotherConnectionsCommitsChangeTheVersion() async throws {
        let fixture = try Fixture { db in try db.execute(sql: "CREATE TABLE t(v)") }
        defer { fixture.remove() }
        let database = try fixture.open()
        let writer = try DatabaseQueue(path: fixture.url.path)

        let start = try await database.version()
        #expect(try await database.version() == start)

        try await writer.write { db in try db.execute(sql: "INSERT INTO t VALUES (1)") }
        let afterInsert = try await database.version()
        #expect(afterInsert.data != start.data)
        #expect(afterInsert.schema == start.schema)

        try await writer.write { db in try db.execute(sql: "CREATE INDEX t_v ON t(v)") }
        let afterIndex = try await database.version()
        #expect(afterIndex.schema != afterInsert.schema)
    }

    @Test func walCommitsChangeTheVersion() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SQLiteCoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "wal.db")
        let writer = try DatabasePool(path: url.path)
        try await writer.write { db in try db.execute(sql: "CREATE TABLE t(v)") }

        let database = try SQLiteDatabase(url: url, mode: .readOnly)
        let start = try await database.version()
        try await writer.write { db in try db.execute(sql: "INSERT INTO t VALUES (1)") }
        #expect(try await database.version().data != start.data)
    }

    @Test func immutableModeNeverSeesAChange() async throws {
        let fixture = try Fixture { db in try db.execute(sql: "CREATE TABLE t(v)") }
        defer { fixture.remove() }
        let database = try fixture.open(.immutable)
        let writer = try DatabaseQueue(path: fixture.url.path)

        let start = try await database.version()
        // Not a new table: SQLite may read the schema again, and calls a table past the file's
        // original end corruption.
        try await writer.write { db in try db.execute(sql: "INSERT INTO t VALUES (1)") }
        #expect(try await database.version() == start)
    }
}
