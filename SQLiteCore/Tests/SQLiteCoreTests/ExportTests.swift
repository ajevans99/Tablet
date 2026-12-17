import Foundation
import GRDB
import Synchronization
import Testing

@testable import SQLiteCore

/// Copying and exporting rows: `RowWriter`, `fetchValues` and `export`.
@Suite struct ExportTests {
    static let tricky = #"a,"b""#

    static func makeFixture() throws -> Fixture {
        try Fixture { db in
            try db.execute(sql: "CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT, amount REAL, data BLOB, \(tricky.sqlIdentifier) TEXT)")
            try db.execute(
                sql: "INSERT INTO t VALUES (?, ?, ?, ?, ?)",
                arguments: [1, "plain", 1.5, Data([0x00, 0xAB]), "x"])
            try db.execute(
                sql: "INSERT INTO t VALUES (?, ?, ?, ?, ?)",
                arguments: [2, "comma, \"quote\"\nline", 1e-5, nil, ""])
            try db.execute(sql: "INSERT INTO t VALUES (3, NULL, 9e999, NULL, 'tab\there')")
            for i in 4...250 {
                try db.execute(sql: "INSERT INTO t (id, name, amount) VALUES (?, ?, ?)", arguments: [i, "row \(i)", Double(i)])
            }
            try db.execute(sql: "CREATE VIEW twice AS SELECT id, name, name FROM t WHERE id <= 2")
        }
    }

    @Test func delimitedTextQuotesOnlyWhatItMustAndKeepsNullApartFromEmpty() {
        let rows: [[DatabaseValue]] = [
            [1.databaseValue, "plain".databaseValue, 1.5.databaseValue, Data([0x00, 0xAB]).databaseValue, "x".databaseValue],
            [2.databaseValue, "comma, \"quote\"\nline".databaseValue, 1e-5.databaseValue, .null, "".databaseValue],
            [3.databaseValue, .null, Double.infinity.databaseValue, .null, "tab\there".databaseValue],
        ]
        let columns = ["id", "name", "amount", "data", Self.tricky]
        let csv = RowWriter(format: .csv, columns: columns).text(rows)
        let expectedCSV = [
            #"id,name,amount,data,"a,""b""""#,
            "1,plain,1.5,00AB,x",
            "2,\"comma, \"\"quote\"\"\nline\",1e-05,,\"\"",
            "3,,Inf,,tab\there",
        ]
        #expect(csv == expectedCSV.joined(separator: "\r\n"))
        let tsv = RowWriter(format: .tsv, columns: columns, includesHeader: false).text(rows)
        #expect(tsv.split(separator: "\n", omittingEmptySubsequences: false).first == "1\tplain\t1.5\t00AB\tx")
        #expect(tsv.hasSuffix("3\t\tInf\t\t\"tab\there\""))
    }

    @Test func jsonKeepsTypesEscapesTextAndRenamesRepeatedKeys() throws {
        let rows: [[DatabaseValue]] = [
            [1.databaseValue, "say \"hi\"\\\n\u{1}é".databaseValue, Data([0xFF]).databaseValue],
            [(-Double.infinity).databaseValue, .null, "".databaseValue],
        ]
        let text = RowWriter(format: .json, columns: ["a", "a", "a_2"]).text(rows)
        let expectedJSON = [
            "[",
            #"  {"a": 1, "a_2": "say \"hi\"\\\n\u0001é", "a_2_2": "/w=="},"#,
            #"  {"a": -9e999, "a_2": null, "a_2_2": ""}"#,
            "]",
            "",
        ]
        #expect(text == expectedJSON.joined(separator: "\n"))
        // It parses, and infinity reads back as a huge number.
        let parsed = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
        #expect(parsed.count == 2)
        #expect(parsed[0]["a_2"] as? String == "say \"hi\"\\\n\u{1}é")
        #expect(RowWriter(format: .json, columns: ["a"]).text([]) == "[]\n")
    }

    @Test func fetchValuesReturnsWholeValuesByKeyAndPosition() async throws {
        let fixture = try Self.makeFixture()
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("t")
        // A tiny preview limit, to show copies aren't cut to it.
        var query = try BrowseQuery(table, spec: QuerySpec(table: table.ref, sort: [SortSpec(column: "id", ascending: false)]))
        query.textPreviewLength = 3
        let rows = try await database.fetchValues(query, at: [.key([2.databaseValue]), .position(0), .position(1), .key([999.databaseValue]), .position(248)])
        #expect(rows.map { $0[0] } == [2, 250, 249, 2].map(\.databaseValue))
        #expect(rows[0][1] == "comma, \"quote\"\nline".databaseValue)

        // A view has no key; rows come by position, in runs.
        let view = try await database.table("twice")
        let byPosition = try await database.fetchValues(BrowseQuery(view), at: [.position(1), .position(0), .position(5)])
        #expect(byPosition.map { $0[0] } == [2, 1].map(\.databaseValue))
        #expect(SQLiteDatabase.runs(of: [5, 1, 2, 3, 9, 2]) == [1..<4, 5..<6, 9..<10])
    }

    @Test(arguments: RowFormat.allCases)
    func exportWritesTheFilteredSortedRowsInFull(format: RowFormat) async throws {
        let fixture = try Self.makeFixture()
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("t")
        let spec = QuerySpec(
            table: table.ref, filters: [Filter(column: "id", .lessThanOrEqual, "3")], sort: [SortSpec(column: "id", ascending: false)])
        let query = try BrowseQuery(table, spec: spec)
        let url = fixture.directory.appending(path: "out.\(format.fileExtension)")
        let reported = Mutex(0)
        let count = try await database.export(query, as: format, to: url) { rows in reported.withLock { $0 = rows } }
        #expect(count == 3)
        #expect(reported.withLock { $0 } == 3)
        let rows = try await database.fetchValues(query, at: (0..<3).map { .position($0) })
        let expected = RowWriter(format: format, columns: query.columns).text(rows)
        let written = try String(contentsOf: url, encoding: .utf8)
        // The file ends with a line break; the clipboard text doesn't.
        #expect(written.trimmingCharacters(in: .newlines) == expected.trimmingCharacters(in: .newlines))
    }

    @Test func exportRespectsTheLimitAndRemovesThePartialFileWhenCancelled() async throws {
        let fixture = try Self.makeFixture()
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("t")
        let limited = try BrowseQuery(table, spec: QuerySpec(table: table.ref, limit: 10))
        let url = fixture.directory.appending(path: "limited.csv")
        #expect(try await database.export(limited, as: .csv, to: url) == 10)
        #expect(try String(contentsOf: url, encoding: .utf8).split(separator: "\r\n").count == 11)

        let cancelled = fixture.directory.appending(path: "cancelled.json")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await database.export(BrowseQuery(table), as: .json, to: cancelled)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: cancelled.path))

        let unwritable = URL(filePath: "/nonexistent-directory/out.csv")
        await #expect(throws: SQLiteCoreError.self) { try await database.export(limited, as: .csv, to: unwritable) }
    }

    @Test func cancellingMidStreamInterruptsTheReadAndRemovesThePartialFile() async throws {
        let fixture = try Fixture { db in
            try db.execute(
                sql: """
                    CREATE VIEW endless AS
                    WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n LIMIT 100000000)
                    SELECT i, printf('row %d', i) AS label FROM n
                    """)
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let view = try await database.table("endless")
        let url = fixture.directory.appending(path: "endless.csv")
        let (started, signal) = AsyncStream.makeStream(of: Int.self)
        let task = Task {
            try await database.export(BrowseQuery(view), as: .csv, to: url) { signal.yield($0) }
        }
        for await rows in started {
            #expect(rows > 0)
            #expect(FileManager.default.fileExists(atPath: url.path))
            break
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
