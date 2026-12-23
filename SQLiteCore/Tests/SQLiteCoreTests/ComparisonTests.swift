import CryptoKit
import Foundation
import GRDB
import Testing

@testable import SQLiteCore

struct ComparisonTests {
    /// A database before and after a migration, each in its own directory.
    private func pair(before: (Database) throws -> Void, after: (Database) throws -> Void) throws -> (Fixture, Fixture) {
        (try Fixture(name: "before.sqlite", before), try Fixture(name: "after.sqlite", after))
    }

    private func digest(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    @Test func schemaChangesAreListedByObjectAndColumn() async throws {
        let (old, new) = try pair(
            before: { db in
                try db.execute(
                    sql: """
                        CREATE TABLE people(id INTEGER PRIMARY KEY, name TEXT, age INTEGER);
                        CREATE TABLE old_only(x);
                        CREATE TABLE same(a,   b);
                        CREATE INDEX people_name ON people(name);
                        CREATE VIEW adults AS SELECT * FROM people WHERE age >= 18;
                        PRAGMA user_version = 1;
                        """)
            },
            after: { db in
                try db.execute(
                    sql: """
                        CREATE TABLE people(id INTEGER PRIMARY KEY, name TEXT NOT NULL, email TEXT);
                        CREATE TABLE new_only(y);
                        CREATE TABLE same(a, b);
                        CREATE INDEX people_name ON people(name);
                        CREATE VIEW adults AS SELECT * FROM people;
                        CREATE TRIGGER stamp AFTER INSERT ON people BEGIN SELECT 1; END;
                        PRAGMA user_version = 2;
                        """)
            })
        defer {
            old.remove()
            new.remove()
        }

        let schema = try await DatabaseComparison(before: old.url, after: new.url).schema()
        #expect(schema.beforeUserVersion == 1 && schema.afterUserVersion == 2)
        #expect(
            schema.changes.map { "\($0.type) \($0.name) \($0.change)" } == [
                "table new_only added", "table old_only removed", "table people changed",
                "view adults changed", "trigger stamp added",
            ])
        // Whitespace alone isn't a change, and unchanged objects are still listed.
        #expect(schema.objects.first { $0.name == "same" }?.change == .unchanged)
        #expect(schema.objects.first { $0.name == "people_name" }?.change == .unchanged)

        let people = try #require(schema.changes.first { $0.name == "people" })
        #expect(people.columns.map { "\($0.name) \($0.change)" } == ["name changed", "age removed", "email added"])
        #expect(people.columns[0].before?.isNotNull == false && people.columns[0].after?.isNotNull == true)
    }

    @Test func rowsAreMatchedByKeyAndComparedByValue() async throws {
        let (old, new) = try pair(
            before: { db in
                try db.execute(
                    sql: """
                        CREATE TABLE people(id INTEGER PRIMARY KEY, name TEXT, age INTEGER);
                        INSERT INTO people VALUES (1, 'Ann', 30), (2, 'Bob', 40), (3, 'Cy', 50);
                        """)
            },
            after: { db in
                try db.execute(
                    sql: """
                        CREATE TABLE people(id INTEGER PRIMARY KEY, name TEXT, email TEXT);
                        INSERT INTO people VALUES (1, 'Ann', 'a@x'), (2, 'Bobby', NULL), (4, 'Dee', NULL);
                        """)
            })
        defer {
            old.remove()
            new.remove()
        }
        let before = (try digest(old.url), try digest(new.url))

        let rows = try await DatabaseComparison(before: old.url, after: new.url).rows(of: "people")
        #expect(rows.key == ["id"] && rows.columns == ["name"])
        #expect(rows.onlyBefore == ["age"] && rows.onlyAfter == ["email"])
        #expect((rows.beforeCount, rows.afterCount) == (3, 3))
        #expect((rows.removed, rows.added, rows.changed, rows.unchanged) == (1, 1, 1, 1))
        #expect(rows.removedRows.map(\.key) == [[Cell(value: 3.databaseValue)]])
        #expect(rows.addedRows.map(\.after) == [[Cell(value: "Dee".databaseValue, length: 3)]])
        let changed = try #require(rows.changedRows.first)
        #expect(changed.key == [Cell(value: 2.databaseValue)] && changed.changedColumns == [0])
        #expect(changed.before == [Cell(value: "Bob".databaseValue, length: 3)])
        #expect(changed.after == [Cell(value: "Bobby".databaseValue, length: 5)])

        // Comparing reads both files without changing them or leaving sidecars.
        #expect((try digest(old.url), try digest(new.url)) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: new.directory.path) == ["after.sqlite"])
    }

    @Test func valuesStoredDifferentlyOrDifferingOnlyInCaseAreChanged() async throws {
        let setup = { (values: String) in
            { (db: Database) in
                try db.execute(sql: "CREATE TABLE t(id INTEGER PRIMARY KEY, n INTEGER, s TEXT COLLATE NOCASE, any)")
                try db.execute(sql: "INSERT INTO t VALUES \(values)")
            }
        }
        let (old, new) = try pair(
            before: setup("(1, 1, 'a', 1), (2, 1, 'a', 1), (3, 1, 'a', 1), (4, 1, 'a', 1)"),
            after: setup("(1, 1, 'a', 1), (2, 1.5, 'a', 1), (3, 1, 'A', 1), (4, 1, 'a', '1')"))
        defer {
            old.remove()
            new.remove()
        }

        let rows = try await DatabaseComparison(before: old.url, after: new.url).rows(of: "t")
        #expect(rows.changed == 3)
        #expect(rows.changedRows.map(\.changedColumns) == [[0], [1], [2]])
    }

    @Test func aChangedPrimaryKeyFallsBackToTheRowid() async throws {
        let (old, new) = try pair(
            before: { db in try db.execute(sql: "CREATE TABLE t(code TEXT PRIMARY KEY, v); INSERT INTO t VALUES ('a', 1), ('b', 2)") },
            after: { db in try db.execute(sql: "CREATE TABLE t(code TEXT, v PRIMARY KEY); INSERT INTO t VALUES ('a', 1), ('b', 3)") })
        defer {
            old.remove()
            new.remove()
        }
        let rows = try await DatabaseComparison(before: old.url, after: new.url).rows(of: "t")
        #expect(rows.key == ["rowid"] && rows.columns == ["code", "v"])
        #expect((rows.removed, rows.added, rows.changed) == (0, 0, 1))
    }

    @Test func aKeyMatchedUnderItsCollationIsComparedByteForByte() async throws {
        let (old, new) = try pair(
            before: { db in
                try db.execute(sql: "CREATE TABLE users(email TEXT COLLATE NOCASE PRIMARY KEY, name)")
                try db.execute(sql: "INSERT INTO users VALUES ('Ann@X.com', 'Ann'), ('bob@x.com', 'Bob')")
            },
            after: { db in
                try db.execute(sql: "CREATE TABLE users(email TEXT COLLATE NOCASE PRIMARY KEY, name)")
                try db.execute(sql: "INSERT INTO users VALUES ('ann@x.com', 'Ann'), ('bob@x.com', 'Bob')")
            })
        defer {
            old.remove()
            new.remove()
        }
        let rows = try await DatabaseComparison(before: old.url, after: new.url).rows(of: "users")
        #expect(rows.key == ["email"] && (rows.removed, rows.added, rows.changed) == (0, 0, 1))
        let changed = try #require(rows.changedRows.first)
        #expect(changed.changedColumns.isEmpty && changed.changedKeyColumns == [0])
        #expect(changed.key == [Cell(value: "Ann@X.com".databaseValue, length: 9)])
        #expect(changed.afterKey == [Cell(value: "ann@x.com".databaseValue, length: 9)])
    }

    @Test func keysThatCantMatchOneToOneFallBackToTheRowid() async throws {
        // NULLs in a rowid table's key would all match one another.
        let nulls = { (second: String) in
            { (db: Database) in
                try db.execute(sql: "CREATE TABLE t(k TEXT PRIMARY KEY, v)")
                try db.execute(sql: "INSERT INTO t VALUES (NULL, 'a'), (NULL, \(second)), ('x', 1)")
            }
        }
        var (old, new) = try pair(before: nulls("'b'"), after: nulls("'b'"))
        var rows = try await DatabaseComparison(before: old.url, after: new.url).rows(of: "t")
        #expect(rows.key == ["rowid"] && rows.isIdentical)
        old.remove()
        new.remove()
        (old, new) = try pair(before: nulls("'b'"), after: nulls("'c'"))
        rows = try await DatabaseComparison(before: old.url, after: new.url).rows(of: "t")
        #expect((rows.removed, rows.added, rows.changed, rows.unchanged) == (0, 0, 1, 2))
        old.remove()
        new.remove()

        // A key whose collation changed matches differently on each side.
        (old, new) = try pair(
            before: { db in try db.execute(sql: "CREATE TABLE t(k TEXT PRIMARY KEY, v); INSERT INTO t VALUES ('a', 1), ('A', 2)") },
            after: { db in
                try db.execute(sql: "CREATE TABLE t(k TEXT COLLATE NOCASE PRIMARY KEY, v); INSERT INTO t VALUES ('a', 1), ('B', 2)")
            })
        defer {
            old.remove()
            new.remove()
        }
        rows = try await DatabaseComparison(before: old.url, after: new.url).rows(of: "t")
        #expect(rows.key == ["rowid"] && (rows.removed, rows.added, rows.changed) == (0, 0, 1))
    }

    @Test func blobsKeepTheirFirstBytesAndVirtualTablesAreMarked() async throws {
        let uuid = Data((0..<16).map { UInt8($0 * 17) })
        let (old, new) = try pair(
            before: { db in
                try db.execute(sql: "CREATE TABLE things(id BLOB PRIMARY KEY, data BLOB) WITHOUT ROWID")
                try db.execute(sql: "INSERT INTO things VALUES (?, zeroblob(1000))", arguments: [uuid])
                try db.execute(sql: "CREATE VIRTUAL TABLE docs USING fts5(body)")
            },
            after: { db in
                try db.execute(sql: "CREATE TABLE things(id BLOB PRIMARY KEY, data BLOB) WITHOUT ROWID")
                try db.execute(sql: "CREATE VIRTUAL TABLE docs USING fts5(body)")
            })
        defer {
            old.remove()
            new.remove()
        }
        let comparison = try await DatabaseComparison(before: old.url, after: new.url)
        let rows = try await comparison.rows(of: "things")
        let removed = try #require(rows.removedRows.first)
        #expect(removed.key == [Cell(value: uuid.databaseValue, length: 16)])
        #expect(removed.before == [Cell(value: Data(count: 16).databaseValue, length: 1000)])

        let schema = try await comparison.schema()
        #expect(schema.objects.filter(\.isVirtual).map(\.name) == ["docs"])
        // FTS5's shadow tables (docs_data, docs_idx, …) aren't listed.
        #expect(schema.objects.map(\.name).sorted() == ["docs", "things"])
    }

    @Test func tablesWithoutACommonKeyCantBeMatched() async throws {
        let (old, new) = try pair(
            before: { db in try db.execute(sql: "CREATE TABLE t(a PRIMARY KEY, b) WITHOUT ROWID; INSERT INTO t VALUES (1, 2)") },
            after: { db in try db.execute(sql: "CREATE TABLE t(a, b PRIMARY KEY) WITHOUT ROWID; INSERT INTO t VALUES (1, 2)") })
        defer {
            old.remove()
            new.remove()
        }
        let rows = try await DatabaseComparison(before: old.url, after: new.url).rows(of: "t")
        #expect(rows.unavailable == .noCommonKey && (rows.beforeCount, rows.afterCount) == (1, 1))
        #expect(!rows.isIdentical)
    }

    @Test func aWALDatabaseWithoutSidecarsIsAttachedImmutable() async throws {
        let old = try Fixture { db in try db.execute(sql: "CREATE TABLE items(id INTEGER PRIMARY KEY, name)") }
        defer { old.remove() }
        let comparison = try await DatabaseComparison(before: old.url, after: Corpus.url("wal-checkpointed.sqlite"))
        #expect(comparison.afterMode == .immutable)
        let rows = try await comparison.rows(of: "items")
        #expect(rows.added == 3 && rows.beforeCount == 0)
    }
}
