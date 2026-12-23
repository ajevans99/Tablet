import Foundation
import GRDB
import Testing

@testable import SQLiteCore

@Suite struct PagingTests {
    @Test func keysetPagingVisitsEveryRowOnceInRowidOrder() async throws {
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE t(id INTEGER PRIMARY KEY, v TEXT)")
            for i in 1...1_000 {
                try db.execute(sql: "INSERT INTO t VALUES (?, ?)", arguments: [i, "row \(i)"])
            }
            // Gaps: keyset paging must not depend on dense rowids.
            try db.execute(sql: "DELETE FROM t WHERE id % 7 = 0")
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("t")
        #expect(table.rowKey == .rowid("rowid"))

        let rows = try await database.browseAll(BrowseQuery(table), pageSize: 64)
        let expected = (1...1_000).filter { $0 % 7 != 0 }.map(Int64.init)
        #expect(ints(rows) == expected)
    }

    @Test func anchorsGiveExactRandomAccessAndExactCount() async throws {
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE t(v INTEGER)")
            for i in 0..<500 {
                try db.execute(sql: "INSERT INTO t(rowid, v) VALUES (?, ?)", arguments: [i * 3 + 10, i])
            }
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("t")
        let query = BrowseQuery(table)
        let estimate = try await database.estimatedRowCount(table)
        #expect(estimate == .estimated(1_498))  // max - min + 1 overestimates sparse rowids
        let combined = try await database.estimate(table)
        #expect(combined.rowCount == estimate)
        #expect(combined.rowidRange == 10...1_507)

        let browser = TableBrowser(database: database, query: query, pageSize: 50, rowCount: estimate)
        await browser.setRowidRange(try await database.rowidRange(table))

        // Before anchors exist, a deep jump is interpolated and flagged as approximate.
        let early = try await browser.loadPage(7)
        #expect(early.isApproximate)

        let background = try database.makeBackgroundConnection()
        for try await batch in background.scanAnchors(query, stride: browser.pageSize) {
            await browser.apply(batch)
        }
        #expect(await browser.rowCount == .exact(500))
        #expect(await browser.generation == 1)

        let page = try await browser.loadPage(7)
        #expect(!page.isApproximate)
        #expect(ints(page.rows) == (350..<400).map(Int64.init))
    }

    /// The scan can finish while a page placed by interpolation is still being read. That page
    /// has to come back placed by anchor: nothing marks it stale afterwards.
    @Test func pageInFlightWhenTheScanFinishesIsPlacedExactly() async throws {
        let fixture = try Fixture { db in
            // Rowids 1–5000 and 1,000,001–1,005,000, so interpolation lands in the gap.
            try db.execute(sql: "CREATE TABLE t(id INTEGER PRIMARY KEY, position INTEGER)")
            try db.execute(
                sql: """
                    WITH RECURSIVE n(x) AS (SELECT 0 UNION ALL SELECT x + 1 FROM n LIMIT 10000)
                    INSERT INTO t SELECT CASE WHEN x < 5000 THEN x + 1 ELSE 995001 + x END, x FROM n
                    """)
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("t")
        let browser = TableBrowser(database: database, query: BrowseQuery(table), pageSize: 256, rowCount: .estimated(10_000))
        await browser.setRowidRange(try await database.rowidRange(table))
        var batches: [AnchorBatch] = []
        for try await batch in browser.scan() { batches.append(batch) }

        // Hold the connection so the page's read waits until the scan has been applied. If the
        // page planned after the scan, it's exact anyway, so slow scheduling can't fail the test.
        let holder = Task { try await database.read { _ in Thread.sleep(forTimeInterval: 0.3) } }
        try await Task.sleep(for: .milliseconds(50))
        let loading = Task { try await browser.loadPage(30) }
        try await Task.sleep(for: .milliseconds(50))
        for batch in batches { await browser.apply(batch) }
        try await holder.value

        let page = try await loading.value
        #expect(!page.isApproximate)
        #expect(page.strategy == "anchor")
        #expect(ints(page.rows, column: 1) == (7680..<7936).map(Int64.init))
    }

    @Test func backwardPagingIsContiguousWithForwardPaging() async throws {
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE t(v INTEGER)")
            for i in 0..<300 { try db.execute(sql: "INSERT INTO t(v) VALUES (?)", arguments: [i]) }
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let query = BrowseQuery(try await database.table("t"))

        let middle = try await database.fetchPage(query, start: .offset(100), limit: 50)
        let before = try await database.fetchPage(query, start: .before(try #require(middle.firstCursor)), limit: 50)
        let after = try await database.fetchPage(query, start: .after(try #require(middle.lastCursor)), limit: 50)
        #expect(ints(before.rows) == (50..<100).map(Int64.init))
        #expect(ints(middle.rows) == (100..<150).map(Int64.init))
        #expect(ints(after.rows) == (150..<200).map(Int64.init))
    }

    @Test(arguments: [true, false])
    func sortedPagingMatchesOrderByIncludingNulls(ascending: Bool) async throws {
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE t(s, label TEXT)")
            // Duplicates, NULLs and mixed storage classes in the sort column.
            let values: [DatabaseValueConvertible?] = [3, nil, "b", 1.5, 3, nil, "a", Data([1]), 3, 2, nil, "b", -1]
            for round in 0..<20 {
                for (i, value) in values.enumerated() {
                    try db.execute(sql: "INSERT INTO t VALUES (?, ?)", arguments: [value, "\(round)-\(i)"])
                }
            }
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("t")
        let query = BrowseQuery(table, sort: SortSpec(column: "s", ascending: ascending))

        let browsed = try await database.browseAll(query, pageSize: 7).map { $0[1].value }
        let direction = ascending ? "ASC" : "DESC"
        let expected = try await database.queue.read { db in
            try DatabaseValue.fetchAll(db, sql: "SELECT label FROM t ORDER BY s \(direction), rowid \(direction)")
        }
        #expect(browsed == expected)

        // Backward from the last page reproduces the same order.
        let lastForward = try await database.fetchPage(query, start: .offset(250), limit: 10)
        let previous = try await database.fetchPage(query, start: .before(try #require(lastForward.firstCursor)), limit: 10)
        #expect(previous.rows.map { $0[1].value } == Array(expected[240..<250]))
    }

    @Test func withoutRowIDTablesPageByCompositePrimaryKey() async throws {
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE t(a TEXT, b INTEGER, v, PRIMARY KEY(a, b)) WITHOUT ROWID")
            for a in ["x", "y", "z"] {
                for b in 0..<40 { try db.execute(sql: "INSERT INTO t VALUES (?, ?, ?)", arguments: [a, b, "\(a)\(b)"]) }
            }
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("t")
        #expect(table.rowKey == .primaryKey(["a", "b"]))
        #expect(try await database.estimatedRowCount(table) == .unknown)

        let rows = try await database.browseAll(BrowseQuery(table), pageSize: 16)
        let labels = rows.map { $0[2].value }
        let expected = ["x", "y", "z"].flatMap { a in (0..<40).map { "\(a)\($0)".databaseValue } }
        #expect(labels == expected)
    }

    @Test func viewsFallBackToOffsetPaging() async throws {
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE t(v INTEGER)")
            for i in 0..<100 { try db.execute(sql: "INSERT INTO t VALUES (?)", arguments: [i]) }
            try db.execute(sql: "CREATE VIEW evens AS SELECT v FROM t WHERE v % 2 = 0")
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let view = try await database.table("evens")
        #expect(view.rowKey == .none)
        let query = BrowseQuery(view)
        #expect(query.page(.offset(20)).segments.map { $0.sql.hasSuffix("LIMIT ? OFFSET ?") } == [true])
        let rows = try await database.browseAll(query, pageSize: 9)
        #expect(ints(rows) == stride(from: 0, to: 100, by: 2).map(Int64.init))
    }
}

@Suite struct QuotingTests {
    @Test func hostileIdentifiersAreQuotedAndValuesAreBound() async throws {
        let tableName = #"we"ird; DROP TABLE x; --"#
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE x(v)")
            try db.execute(
                sql: """
                    CREATE TABLE \(tableName.sqlIdentifier)(
                        "rowid" TEXT, "sel""ect" INTEGER, "order" TEXT)
                    """)
            for i in 0..<30 {
                try db.execute(
                    sql: "INSERT INTO \(tableName.sqlIdentifier) VALUES (?, ?, ?)",
                    arguments: ["shadow \(i)", i, "o'\(i)"]
                )
            }
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table(tableName)
        // The declared "rowid" column shadows the real rowid, so paging uses _rowid_.
        #expect(table.rowKey == .rowid("_rowid_"))

        let query = BrowseQuery(table, sort: SortSpec(column: #"sel"ect"#, ascending: false))
        let cursor = RowCursor(sortValues: ["o'1; --".databaseValue], key: [42.databaseValue])
        let pageQuery = query.page(.after(cursor))
        let sql = pageQuery.segments.map(\.sql).joined(separator: "\n")
        #expect(sql.contains(#""we""ird; DROP TABLE x; --""#))
        #expect(sql.contains(#""sel""ect""#))
        #expect(!sql.contains("o'1"))
        #expect(!sql.contains("42"))
        // Descending: rows after the cursor, then the NULLs, which need no value.
        #expect(pageQuery.segments.map(\.arguments.isEmpty) == [false, true])

        let rows = try await database.browseAll(query, pageSize: 8)
        #expect(ints(rows, column: 1) == (0..<30).reversed().map(Int64.init))
        #expect(rows[0][0].value == "shadow 29".databaseValue)
    }
}
