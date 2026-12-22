import Foundation
import GRDB
import Testing

@testable import SQLiteCore

/// `QuerySpec` compilation and filtered, sorted paging.
@Suite struct QuerySpecTests {
    static let weird = #"we"ird %_col"#

    /// Every storage class, NULLs, duplicates, empty strings and a hostile column name.
    static func makeFixture() throws -> Fixture {
        try Fixture { db in
            try db.execute(
                sql: """
                    CREATE TABLE items (
                        id INTEGER PRIMARY KEY, name TEXT, score REAL, done BOOLEAN, misc,
                        \(weird.sqlIdentifier) TEXT, payload BLOB
                    )
                    """)
            try db.execute(sql: "CREATE INDEX items_score ON items(score)")
            for i in 1...300 {
                let name: (any DatabaseValueConvertible)? = i % 10 == 0 ? nil : (i % 10 == 1 ? "" : "Item \(i % 37)")
                let score: (any DatabaseValueConvertible)? = i % 7 == 0 ? nil : Double(i % 13) / 2
                let misc: (any DatabaseValueConvertible)? =
                    switch i % 4 {
                    case 0: i
                    case 1: "\(i)"
                    case 2: Double(i) + 0.5
                    default: nil
                    }
                let weird = i % 5 == 0 ? "50% off_now" : "plain \(i)"
                let payload: (any DatabaseValueConvertible)? = i % 6 == 0 ? Data([UInt8(i % 256)]) : nil
                try db.execute(
                    sql: "INSERT INTO items VALUES (?, ?, ?, ?, ?, ?, ?)",
                    arguments: [i, name, score, i % 3 == 0, misc, weird, payload]
                )
            }
            try db.execute(sql: "CREATE VIEW scored AS SELECT id, name, score FROM items WHERE score IS NOT NULL")
        }
    }

    /// Pages through `spec` the way the grid does, optionally after the background scan, and
    /// returns the first column of every row plus the strategies used.
    static func browse(
        _ database: SQLiteDatabase, _ spec: QuerySpec, pageSize: Int = 7, scan: Bool, rowidLimit: Int = 8_000_000
    ) async throws -> (ids: [DatabaseValue], strategies: Set<String>, count: RowCount) {
        let table = try await database.table(spec.table.name)
        let browser = TableBrowser(
            database: database, query: try BrowseQuery(table, spec: spec), pageSize: pageSize, rowidSnapshotLimit: rowidLimit
        )
        if scan {
            let background = try database.makeBackgroundConnection()
            for try await batch in browser.scan(on: background) {
                await browser.apply(batch)
            }
        }
        var ids: [DatabaseValue] = []
        var strategies: Set<String> = []
        var index = 0
        while true {
            let page = try await browser.loadPage(index)
            ids += page.rows.map { $0[0].value }
            strategies.insert(page.strategy)
            if page.rows.count < pageSize { break }
            index += 1
        }
        return (ids, strategies, await browser.rowCount)
    }

    struct Case: Sendable, CustomTestStringConvertible {
        var spec: QuerySpec
        var expectedSQL: String
        var testDescription: String { expectedSQL }
    }

    static let items = TableRef(name: "items")
    static let cases: [Case] = [
        Case(
            spec: QuerySpec(table: items, filters: [Filter(column: "name", .contains, "item 1")], sort: [SortSpec(column: "score")]),
            expectedSQL: "SELECT id FROM items WHERE name LIKE '%item 1%' ORDER BY score, rowid"
        ),
        Case(
            spec: QuerySpec(table: items, filters: [Filter(column: "score", .greaterThanOrEqual, "2")], sort: [SortSpec(column: "score", ascending: false)]),
            expectedSQL: "SELECT id FROM items WHERE score >= 2 ORDER BY score DESC, rowid DESC"
        ),
        Case(
            spec: QuerySpec(table: items, sort: [SortSpec(column: "score", ascending: false)]),
            expectedSQL: "SELECT id FROM items ORDER BY score DESC, rowid DESC"
        ),
        Case(
            spec: QuerySpec(table: items, sort: [SortSpec(column: "done", ascending: false), SortSpec(column: "score")]),
            expectedSQL: "SELECT id FROM items ORDER BY done DESC, score ASC, rowid DESC"
        ),
        Case(
            spec: QuerySpec(
                table: items, filters: [Filter(column: "score", .lessThan, "3")], sort: [SortSpec(column: "name"), SortSpec(column: "score", ascending: false)]),
            expectedSQL: "SELECT id FROM items WHERE score < 3 ORDER BY name ASC, score DESC, rowid ASC"
        ),
        Case(
            // `misc` has no declared type, so "4" is compared as the number 4 and matches 4 but not '4'.
            spec: QuerySpec(table: items, filters: [Filter(column: "misc", .lessThan, "40")], sort: [SortSpec(column: "misc")]),
            expectedSQL: "SELECT id FROM items WHERE misc < 40 ORDER BY misc, rowid"
        ),
        Case(
            spec: QuerySpec(table: items, filters: [Filter(column: "name", .isNull), Filter(column: "done", .equals, "true")]),
            expectedSQL: "SELECT id FROM items WHERE name IS NULL AND done = 1 ORDER BY rowid"
        ),
        Case(
            spec: QuerySpec(table: items, filters: [Filter(column: "name", .notEquals, "")], sort: [SortSpec(column: "name", ascending: false)]),
            expectedSQL: "SELECT id FROM items WHERE name IS NULL OR name <> '' ORDER BY name DESC, rowid DESC"
        ),
        Case(
            spec: QuerySpec(table: items, filters: [.anyColumn(contains: "% OFF_")]),
            expectedSQL: "SELECT id FROM items WHERE \(weird.sqlIdentifier) = '50% off_now' ORDER BY rowid"
        ),
        Case(
            // A view has no key: every other column breaks ties, so OFFSET pages agree on an order.
            spec: QuerySpec(table: TableRef(name: "scored"), filters: [Filter(column: "score", .greaterThan, "3")], sort: [SortSpec(column: "name")]),
            expectedSQL: "SELECT id FROM scored WHERE score > 3 ORDER BY name, id, score"
        ),
    ]

    @Test(arguments: cases)
    func filteredAndSortedPagingMatchesTheEquivalentQuery(_ testCase: Case) async throws {
        let fixture = try Self.makeFixture()
        defer { fixture.remove() }
        let database = try fixture.open()
        let expected = try await database.expected(testCase.expectedSQL)
        #expect(!expected.isEmpty)

        let keyset = try await Self.browse(database, testCase.spec, scan: false)
        #expect(keyset.ids == expected)

        let scanned = try await Self.browse(database, testCase.spec, scan: true)
        #expect(scanned.ids == expected)
        #expect(scanned.count == .exact(expected.count))
        // Sorted or filtered rowid tables page through the snapshot once the scan is done.
        if testCase.spec.table.name == "items", testCase.spec.isFiltered || !testCase.spec.sort.isEmpty {
            #expect(scanned.strategies == ["snapshot"])
        }

        // Too many rows for the snapshot: the scan gives up on it and anchors still work.
        let anchored = try await Self.browse(database, testCase.spec, scan: true, rowidLimit: 5)
        #expect(anchored.ids == expected)
        #expect(!anchored.strategies.contains("snapshot"))
    }

    @Test(arguments: [true, false])
    func backwardPagesMatchForwardPagesAcrossNulls(ascending: Bool) async throws {
        let fixture = try Self.makeFixture()
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("items")
        let spec = QuerySpec(table: Self.items, filters: [Filter(column: "id", .greaterThan, "20")], sort: [SortSpec(column: "score", ascending: ascending)])
        let query = try BrowseQuery(table, spec: spec)
        let direction = ascending ? "ASC" : "DESC"
        let expected = try await database.expected("SELECT id FROM items WHERE id > 20 ORDER BY score \(direction), rowid \(direction)")

        // Walk backward from every page start, including ones whose cursor has a NULL score.
        for start in stride(from: 10, to: expected.count, by: 10) {
            let page = try await database.fetchPage(query, start: .offset(start), limit: 10)
            let before = try await database.fetchPage(query, start: .before(try #require(page.firstCursor)), limit: 10)
            #expect(before.rows.map { $0[0].value } == Array(expected[(start - 10)..<start]))
        }
    }

    /// A single sort term must page by index ranges in both directions and on both sides of the
    /// NULLs. An `OR` of the cases made SQLite scan the index from the start when descending:
    /// 190 ms for a deep page of a million rows instead of 0.05 ms.
    @Test func singleColumnSortPagesSeekTheIndex() async throws {
        let fixture = try Self.makeFixture()
        defer { fixture.remove() }
        let database = try fixture.open()
        let query = BrowseQuery(try await database.table("items"), sort: SortSpec(column: "score"))
        var descending = query
        descending.sort = [SortSpec(column: "score", ascending: false)]
        let cursors = [
            RowCursor(sortValues: [(2.5).databaseValue], key: [100.databaseValue]),
            RowCursor(sortValues: [.null], key: [100.databaseValue]),
        ]
        for query in [query, descending] {
            for cursor in cursors {
                for start in [PageStart.after(cursor), .atOrAfter(cursor), .before(cursor)] {
                    for segment in query.page(start).segments {
                        let arguments = segment.arguments + [10]
                        let details = try await database.queue.read { db in
                            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + segment.sql, arguments: arguments).map { $0["detail"] as String }
                        }
                        #expect(details.allSatisfy { $0.contains("SEARCH") && $0.contains("items_score") }, "\(segment.sql): \(details)")
                    }
                }
            }
        }
    }

    @Test func valuesAreComparedWithTheColumnsAffinity() async throws {
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE a(t TEXT, i INTEGER, r REAL, u, b BOOLEAN)")
            try db.execute(sql: "INSERT INTO a VALUES ('007', 7, 7.0, 7, 1), ('7', 8, 7.5, '7', 0), ('x', NULL, NULL, 7.0, NULL)")
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("a")
        func rows(_ filter: Filter) async throws -> [Int64?] {
            let query = try BrowseQuery(table, spec: QuerySpec(table: table.ref, filters: [filter]))
            return ints(try await database.fetchPage(query, start: .first, limit: 10).rows, column: 1)
        }
        #expect(try await rows(Filter(column: "t", .equals, "007")) == [7])  // TEXT: '007' isn't '7'
        #expect(try await rows(Filter(column: "i", .equals, "7")) == [7])  // INTEGER affinity converts '7'
        #expect(try await rows(Filter(column: "r", .equals, "7")) == [7])  // 7 = 7.0
        #expect(try await rows(Filter(column: "u", .equals, "7")) == [7, nil])  // no affinity: number 7 matches 7 and 7.0, not '7'
        #expect(try await rows(Filter(column: "u", .equals, "abc")) == [])
        #expect(try await rows(Filter(column: "b", .equals, "true")) == [7])
        #expect(try await rows(Filter(column: "b", .equals, "no")) == [8])
        #expect(try await rows(Filter(column: "i", .notEquals, "7")) == [8, nil])  // "is not" keeps NULLs
        #expect(try await rows(Filter(column: "t", .contains, "0")) == [7])
        #expect(try await rows(Filter(column: "t", .beginsWith, "X")) == [nil])  // LIKE ignores ASCII case
    }

    @Test func storedValuesAreComparedAsTheyWereStored() async throws {
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE a(id INTEGER PRIMARY KEY, u, t TEXT, i INTEGER)")
            try db.execute(
                sql: "INSERT INTO a VALUES (1, '00123', '7', 7), (2, '42', 'x', 8), (3, 42, '42', 42), (4, x'00ff', NULL, NULL), (5, 2.5, NULL, NULL)"
            )
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("a")
        func ids(_ filter: Filter?) async throws -> [Int64?] {
            let query = try BrowseQuery(table, spec: QuerySpec(table: table.ref, filters: [try #require(filter)]))
            return ints(try await database.fetchPage(query, start: .first, limit: 10).rows)
        }
        // Without a declared type nothing is converted: text that looks like a number stays text.
        #expect(try await ids(Filter(column: "u", equalTo: "00123".databaseValue)) == [1])
        #expect(try await ids(Filter(column: "u", equalTo: "42".databaseValue)) == [2])
        #expect(try await ids(Filter(column: "u", .equals, "42")) == [3])  // typed, 42 is a number
        #expect(try await ids(Filter(column: "u", equalTo: 42.databaseValue)) == [3])
        #expect(try await ids(Filter(column: "u", equalTo: Data([0x00, 0xFF]).databaseValue)) == [4])
        #expect(try await ids(Filter(column: "u", equalTo: 2.5.databaseValue)) == [5])
        // Declared columns apply their affinity, as SQLite does when it checks a foreign key.
        #expect(try await ids(Filter(column: "t", equalTo: 7.databaseValue)) == [1])
        #expect(try await ids(Filter(column: "i", equalTo: "42".databaseValue)) == [3])
        #expect(Filter(column: "u", equalTo: .null) == nil)
    }

    @Test func identifiersAreQuotedAndValuesBound() async throws {
        let fixture = try Self.makeFixture()
        defer { fixture.remove() }
        let database = try fixture.open()
        let table = try await database.table("items")
        let hostile = "x'); DROP TABLE items; --"
        let spec = QuerySpec(
            table: Self.items, filters: [Filter(column: Self.weird, .equals, hostile), Filter(column: "name", .contains, "50%")],
            sort: [SortSpec(column: Self.weird, ascending: false)]
        )
        let query = try BrowseQuery(table, spec: spec)
        let sql = query.page(.first).segments.map(\.sql).joined()
        #expect(sql.contains(#""we""ird %_col""#))
        #expect(!sql.contains("DROP"))
        #expect(!sql.contains("50%"))
        #expect(query.predicate?.arguments == [hostile.databaseValue, "%50\\%%".databaseValue])
        #expect(try await database.fetchPage(query, start: .first, limit: 10).rows.isEmpty)
        #expect(try await database.exactRowCount(Self.items) == 300)

        // `_` and `%` are literal: only the rows containing an underscore match.
        let underscore = try BrowseQuery(table, spec: QuerySpec(table: Self.items, filters: [Filter(column: Self.weird, .contains, "_")]))
        #expect(try await database.browseAll(underscore, pageSize: 50).count == 60)
    }

    @Test func unknownColumnsAreReportedByName() async throws {
        let fixture = try Self.makeFixture()
        defer { fixture.remove() }
        let table = try await fixture.open().table("items")
        #expect(throws: SQLiteCoreError.unknownColumn("nope")) {
            try BrowseQuery(table, spec: QuerySpec(table: Self.items, filters: [Filter(column: "nope", .isNull)]))
        }
        #expect(throws: SQLiteCoreError.unknownColumn("gone")) {
            try BrowseQuery(table, spec: QuerySpec(table: Self.items, sort: [SortSpec(column: "gone")]))
        }
        #expect(throws: SQLiteCoreError.unknownColumn("missing")) {
            try BrowseQuery(table, spec: QuerySpec(table: Self.items, columns: ["id", "missing"]))
        }
        // Names match case-insensitively, as in SQL, and resolve to the declared spelling.
        let query = try BrowseQuery(table, spec: QuerySpec(table: Self.items, columns: ["NAME"], sort: [SortSpec(column: "Score")]))
        #expect(query.columns == ["name"])
        #expect(query.sort == [SortSpec(column: "score")])
    }

    @Test func anyColumnSearchSkipsBlobColumnsAndNegationsNeedEveryColumn() async throws {
        let fixture = try Self.makeFixture()
        defer { fixture.remove() }
        let table = try await fixture.open().table("items")
        let contains = try FilterCompiler.predicate(for: .anyColumn(contains: "a"), columns: table.columns)
        #expect(contains.arguments.count == 6)  // every column but `payload`
        #expect(contains.sql.contains(" OR "))
        #expect(!contains.sql.contains("payload"))
        let negated = try FilterCompiler.predicate(for: Filter(column: nil, .doesNotContain, "a"), columns: table.columns)
        #expect(negated.sql.contains(" AND "))
    }

    @Test func limitCapsRowsAndCount() async throws {
        let fixture = try Self.makeFixture()
        defer { fixture.remove() }
        let database = try fixture.open()
        let spec = QuerySpec(table: Self.items, sort: [SortSpec(column: "score", ascending: false)], limit: 20)
        let expected = try await database.expected("SELECT id FROM items ORDER BY score DESC, rowid DESC LIMIT 20")
        for scan in [false, true] {
            let result = try await Self.browse(database, spec, scan: scan)
            #expect(result.ids == expected)
            #expect(result.count == .exact(20))
        }
    }

    @Test func specsRoundTripThroughJSON() throws {
        let spec = QuerySpec(
            table: TableRef(name: "events"), columns: ["id", "name"],
            filters: [
                Filter(column: "amount", .greaterThan, "10"), .anyColumn(contains: "café"),
                try #require(Filter(column: "code", equalTo: "00123".databaseValue)),
            ],
            sort: [SortSpec(column: "name", ascending: false)], limit: 50
        )
        let data = try JSONEncoder().encode(spec)
        #expect(try JSONDecoder().decode(QuerySpec.self, from: data) == spec)

        // The stored format, which saved queries and window restoration depend on.
        let stored =
            #"{"table":{"schema":"main","name":"t"},"filters":[{"column":"a","comparison":"isNull","value":""}],"sort":[{"column":"a","ascending":false}]}"#
        let decoded = try JSONDecoder().decode(QuerySpec.self, from: Data(stored.utf8))
        #expect(decoded == QuerySpec(table: TableRef(name: "t"), filters: [Filter(column: "a", .isNull)], sort: [SortSpec(column: "a", ascending: false)]))
    }

    @Test func typedFiltersParse() {
        let columns = ["name", "created at", "created", "Score", "a:b"]
        func parse(_ text: String) -> Filter? { Filter(parsing: text, columns: columns) }
        #expect(parse("name contains bob") == Filter(column: "name", .contains, "bob"))
        #expect(parse("name: bob") == Filter(column: "name", .contains, "bob"))
        #expect(parse("Name = 'Bob Smith'") == Filter(column: "name", .equals, "Bob Smith"))
        #expect(parse("score>=10") == Filter(column: "Score", .greaterThanOrEqual, "10"))
        #expect(parse("created at < 2024-01-01") == Filter(column: "created at", .lessThan, "2024-01-01"))
        #expect(parse("created is null") == Filter(column: "created", .isNull))
        #expect(parse("name is not empty") == Filter(column: "name", .isNotEmpty))
        #expect(parse("name starts with A") == Filter(column: "name", .beginsWith, "A"))
        #expect(parse("name does not contain x") == Filter(column: "name", .doesNotContain, "x"))
        #expect(parse("name is bob") == Filter(column: "name", .equals, "bob"))
        #expect(parse("name is not bob") == Filter(column: "name", .notEquals, "bob"))
        #expect(parse(#""a:b" != x"#) == Filter(column: "a:b", .notEquals, "x"))
        #expect(parse("name <> \"\"") == nil)  // an empty value means nothing was typed yet
        for text in ["name", "bob", "name >", "nameish = 3", ""] {
            #expect(parse(text) == nil, "\(text)")
        }
        #expect(parse("name is nullable") == Filter(column: "name", .equals, "nullable"))
    }
}
