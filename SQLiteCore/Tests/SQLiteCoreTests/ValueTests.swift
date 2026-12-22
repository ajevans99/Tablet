import Foundation
import GRDB
import Testing

@testable import SQLiteCore

@Suite struct ValueTests {
    @Test func cellsKeepTheStorageClassSQLiteStored() async throws {
        let fixture = try Fixture { db in
            // `anything` has no declared type (BLOB affinity: no conversions);
            // `n` has INTEGER affinity, which keeps non-numeric text as TEXT.
            try db.execute(sql: "CREATE TABLE t(anything, n INTEGER)")
            let rows: [[DatabaseValueConvertible?]] = [
                [nil, nil],
                [42, "42"],
                [4.5, "4.5"],
                ["42", "abc"],
                ["", 7],
                [Data([0xDE, 0xAD]), Data([0x01])],
            ]
            for row in rows { try db.execute(sql: "INSERT INTO t VALUES (?, ?)", arguments: StatementArguments(row)) }
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("t")
        let page = try await database.fetchPage(BrowseQuery(table), start: .first, limit: 10)

        let classes = page.rows.map { $0.map(\.storageClass) }
        #expect(
            classes == [
                [.null, .null],
                [.integer, .integer],  // "42" converted by INTEGER affinity
                [.real, .real],  // "4.5" converted to REAL
                [.text, .text],  // "42" stays TEXT without affinity; "abc" can't convert
                [.text, .integer],  // empty string is TEXT, not NULL
                [.blob, .blob],
            ])
        #expect(page.rows[4][0].value == "".databaseValue)
        #expect(page.rows[4][0].value != .null)
        #expect(page.rows[5][0].value == Data([0xDE, 0xAD]).databaseValue)
        #expect(page.rows[5][0].length == 2)
    }

    @Test func longTextAndLargeBlobsArePreviewedNotLoaded() async throws {
        let longText = String(repeating: "é", count: 2_000)
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE t(body TEXT, payload BLOB)")
            try db.execute(sql: "INSERT INTO t VALUES (?, zeroblob(1000000))", arguments: [longText])
            try db.execute(sql: "INSERT INTO t VALUES ('short', x'0102')")
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let query = BrowseQuery(try await database.table("t"))
        #expect(query.textPreviewLength == 512)
        let page = try await database.fetchPage(query, start: .first, limit: 10)

        let text = page.rows[0][0]
        #expect(text.storageClass == .text)
        #expect(text.isTruncated)
        #expect(text.length == 2_000)
        if case .string(let prefix) = text.value.storage {
            #expect(prefix.unicodeScalars.count == 512)
        }

        let blob = page.rows[0][1]
        #expect(blob.storageClass == .blob)
        #expect(blob.isTruncated)
        #expect(blob.length == 1_000_000)
        #expect(blob.value == Data().databaseValue)

        #expect(!page.rows[1][0].isTruncated)
        #expect(!page.rows[1][1].isTruncated)
        #expect(page.rows[1][1].value == Data([1, 2]).databaseValue)

        // The full value is still reachable on demand, whole or bounded.
        #expect(page.rowKeys == [[1.databaseValue], [2.databaseValue]])
        let full = try await database.fetchCell(query, column: "body", at: .key(page.rowKeys[0]))
        #expect(full?.value == longText.databaseValue)
        #expect(full?.isTruncated == false)
        let prefix = try #require(try await database.fetchCell(query, column: "body", at: .key(page.rowKeys[0]), limit: 100))
        #expect(prefix.value == String(repeating: "é", count: 100).databaseValue)
        #expect(prefix.length == 2_000 && prefix.isTruncated)
        let bytes = try #require(try await database.fetchCell(query, column: "payload", at: .key(page.rowKeys[0]), limit: 16))
        #expect(bytes.value == Data(count: 16).databaseValue)
        #expect(bytes.length == 1_000_000 && bytes.isTruncated)
        #expect(try await database.fetchCell(query, column: "body", at: .key([3.databaseValue])) == nil)
    }

    @Test func rowsAreFoundAgainByKeyOrPosition() async throws {
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE t(id INTEGER PRIMARY KEY, name TEXT)")
            try db.execute(sql: "INSERT INTO t VALUES (10, 'ten'), (20, 'twenty'), (30, 'thirty')")
            try db.execute(sql: "CREATE VIEW v AS SELECT name FROM t")
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("t")
        let query = BrowseQuery(table, sort: SortSpec(column: "name"))
        let row = try await database.fetchRow(query, at: .key([20.databaseValue]))
        #expect(row?.map(\.value) == [20.databaseValue, "twenty".databaseValue])

        // A view has no key, so rows are found by their position in the query's order.
        let view = BrowseQuery(try await database.table("v"), sort: SortSpec(column: "name", ascending: false))
        let page = try await database.fetchPage(view, start: .first, limit: 10)
        #expect(page.rowKeys == [[], [], []])
        #expect(try await database.fetchRow(view, at: .position(2))?.map(\.value) == ["ten".databaseValue])
        #expect(try await database.fetchCell(view, column: "name", at: .position(0))?.value == "twenty".databaseValue)
        #expect(try await database.fetchRow(view, at: .position(3)) == nil)
    }

    @Test func affinityFollowsSQLiteRules() {
        #expect(Affinity(declaredType: "BIGINT") == .integer)
        #expect(Affinity(declaredType: "VARCHAR(20)") == .text)
        #expect(Affinity(declaredType: "") == .blob)
        #expect(Affinity(declaredType: "DOUBLE PRECISION") == .real)
        #expect(Affinity(declaredType: "DECIMAL(10,2)") == .numeric)
        // "FLOATING POINT" contains "INT": the INTEGER rule wins.
        #expect(Affinity(declaredType: "FLOATING POINT") == .integer)
        #expect(ColumnPresentation(declaredType: "BOOLEAN") == .boolean)
        #expect(ColumnPresentation(declaredType: "DATETIME") == .date)
        // JSON has NUMERIC affinity but holds text.
        #expect(Affinity(declaredType: "JSON") == .numeric)
        #expect(ColumnPresentation(declaredType: "JSON") == .json)
    }
}
