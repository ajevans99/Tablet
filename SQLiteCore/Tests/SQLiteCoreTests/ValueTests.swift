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

        // The full value is still reachable on demand.
        let full = try await database.fetchValue(query, column: "body", at: RowCursor(key: [1.databaseValue]))
        #expect(full == longText.databaseValue)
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
    }
}
