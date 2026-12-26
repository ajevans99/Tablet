import CryptoKit
import Foundation
import GRDB
import Testing

@testable import SQLiteCore

@Suite struct OpenModeTests {
    private func digest(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    @Test func openingAndBrowsingNeverModifiesTheFile() async throws {
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE t(id INTEGER PRIMARY KEY, v)")
            for i in 0..<2_000 { try db.execute(sql: "INSERT INTO t(v) VALUES (?)", arguments: [i]) }
        }
        defer { fixture.remove() }
        let before = try digest(fixture.url)
        let modified = try fixture.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate

        let database = try fixture.open()
        let table = try await database.table("t")
        _ = try await database.info()
        _ = try await database.browseAll(BrowseQuery(table, sort: SortSpec(column: "v", ascending: false)), pageSize: 128)
        #expect(try await database.info().journalMode == "delete")
        await #expect(throws: DatabaseError.self) {
            try await database.queue.read { db in try db.execute(sql: "DELETE FROM t") }
        }

        #expect(try digest(fixture.url) == before)
        #expect(try fixture.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == modified)
        let siblings = try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)
        #expect(siblings == [fixture.url.lastPathComponent])  // no -wal/-shm/-journal created
    }

    @Test func immutableModeIgnoresUncheckpointedWALContent() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SQLiteCoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "wal.db")

        // A writer in WAL mode whose last commits are still only in the -wal file.
        let writer = try DatabasePool(path: url.path)
        try await writer.write { db in
            try db.execute(sql: "CREATE TABLE t(v)")
            for i in 0..<100 { try db.execute(sql: "INSERT INTO t VALUES (?)", arguments: [i]) }
        }
        try await writer.writeWithoutTransaction { db in _ = try db.checkpoint(.truncate) }
        try await writer.write { db in
            for i in 100..<150 { try db.execute(sql: "INSERT INTO t VALUES (?)", arguments: [i]) }
        }
        let header = try DatabaseFileHeader(contentsOf: url)
        #expect(header.isWAL)

        let readOnly = try SQLiteDatabase(url: url, mode: .readOnly)
        let immutable = try SQLiteDatabase(url: url, mode: .immutable)
        #expect(try await readOnly.exactRowCount(TableRef(name: "t")) == 150)
        #expect(try await immutable.exactRowCount(TableRef(name: "t")) == 100)  // stale: WAL ignored
        #expect(try await readOnly.info().journalMode == "wal")
        try writer.close()
    }

    @Test func immutableURIEscapesReservedCharacters() {
        let url = URL(filePath: "/tmp/a b/what?#%.db")
        #expect(SQLiteDatabase.sqlitePath(for: url, mode: .immutable) == "file:/tmp/a%20b/what%3F%23%25.db?mode=ro&immutable=1")
        #expect(SQLiteDatabase.sqlitePath(for: url, mode: .readOnly) == "/tmp/a b/what?#%.db")
    }

    @Test func immutableModeOpensPathsWithReservedCharacters() async throws {
        let fixture = try Fixture(name: "odd ?#% name.db") { db in
            try db.execute(sql: "CREATE TABLE t(v); INSERT INTO t VALUES (1)")
        }
        defer { fixture.remove() }
        #expect(try await fixture.open(.immutable).exactRowCount(TableRef(name: "t")) == 1)
    }

    @Test func cancellingTheTaskInterruptsARunningQuery() async throws {
        let fixture = try Fixture { db in
            // Counting this view never finishes on its own.
            try db.execute(
                sql: """
                    CREATE VIEW forever AS
                    WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c) SELECT x FROM c
                    """)
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let task = Task { try await database.exactRowCount(TableRef(name: "forever")) }
        try await Task.sleep(for: .milliseconds(100))
        let clock = ContinuousClock()
        let start = clock.now
        task.cancel()
        let result = await task.result
        #expect(clock.now - start < .seconds(1))
        #expect(throws: CancellationError.self) { try result.get() }

        // The connection is usable afterwards, and interrupt() works without a task. Both
        // surface as CancellationError, never as GRDB's SQLITE_INTERRUPT.
        #expect(try await database.exactRowCount(TableRef(name: "sqlite_schema")) == 1)
        let second = Task { try await database.exactRowCount(TableRef(name: "forever")) }
        try await Task.sleep(for: .milliseconds(100))
        database.interrupt()
        await #expect(throws: CancellationError.self) { try await second.value }
    }

    @Test func headerRejectsNonDatabases() throws {
        #expect(throws: SQLiteCoreError.notADatabase) {
            try DatabaseFileHeader(bytes: Array("hello, world".utf8) + Array(repeating: 0, count: 100))
        }
    }

    @Test func estimatedCountPrefersStatistics() async throws {
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE t(v); CREATE INDEX t_v ON t(v)")
            for i in 0..<300 { try db.execute(sql: "INSERT INTO t VALUES (?)", arguments: [i % 10]) }
            try db.execute(sql: "ANALYZE")
            try db.execute(sql: "INSERT INTO t VALUES (1)")  // stats are now stale by one row
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("t")
        #expect(try await database.estimatedRowCount(table) == .estimated(300))
        #expect(try await database.exactRowCount(table.ref) == 301)
        #expect(table.isIndexedLeading("v"))
    }

    @Test func rowidRangeSeeksInsteadOfScanning() async throws {
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE t(id INTEGER PRIMARY KEY, v)")
            for i in [5, 9, 40] { try db.execute(sql: "INSERT INTO t VALUES (?, 'x')", arguments: [i]) }
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("t")
        #expect(try await database.rowidRange(table) == 5...40)
        #expect(try await database.estimatedRowCount(table) == .estimated(36))

        // A combined `SELECT min(r), max(r)` plan says "SCAN t"; the subqueries must search.
        let sql = SQLiteDatabase.rowidRangeSQL(rowid: "rowid", table: table.ref)
        let plan = try await database.queue.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN \(sql)").map { $0["detail"] as String }
        }
        #expect(plan.filter { $0.hasPrefix("SEARCH") }.count == 2, "\(plan)")
        #expect(!plan.contains { $0.hasPrefix("SCAN") && $0 != "SCAN CONSTANT ROW" }, "\(plan)")
    }

    /// A connection from before the move stays broken, and breaks new ones too, until it's closed.
    @Test func aMovedDatabaseOpensOnceEarlierConnectionsAreClosed() async throws {
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE t(n); INSERT INTO t VALUES (1)")
        }
        defer { fixture.remove() }
        let writer = try DatabaseQueue(path: fixture.url.path)
        try await writer.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA journal_mode = WAL; INSERT INTO t VALUES (2)") }
        let database = try fixture.open()
        let background = try database.makeBackgroundConnection()
        _ = try await background.schema()
        try writer.close()

        let moved = fixture.directory.appending(path: "moved.sqlite")
        for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: fixture.url.path + suffix) {
            try FileManager.default.moveItem(atPath: fixture.url.path + suffix, toPath: moved.path + suffix)
        }
        await database.closeAll()
        await #expect(throws: SQLiteCoreError.self) { try await background.schema() }
        let reopened = try SQLiteDatabase(url: moved)
        let table = try await reopened.table("t")
        #expect(try await reopened.exactRowCount(table.ref) == 2)
    }
}
