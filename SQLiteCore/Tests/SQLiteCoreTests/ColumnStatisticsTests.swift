import Foundation
import GRDB
import Testing

@testable import SQLiteCore

struct ColumnStatisticsTests {
    let fixture: Fixture

    init() throws {
        fixture = try Fixture { db in
            try db.execute(
                sql: """
                    CREATE TABLE t(id INTEGER PRIMARY KEY, score, label TEXT, ratio REAL, tag TEXT COLLATE NOCASE);
                    INSERT INTO t(score, label, ratio, tag) VALUES
                        (1, 'a', 0.0, 'x'), (2, 'bb', 2.5, 'X'), (2, 'bb', 5.0, 'y'), (3, NULL, 7.5, 'y'),
                        (5, 'cccc', 10.0, NULL), ('five', 'a', NULL, 'z'), (NULL, 'a', 1.0, 'Y'), (x'00ff', 'dd', 9.9, 'x');
                    """)
        }
    }

    private func statistics(_ column: String, filters: [Filter] = [], limit: Int? = nil) async throws -> ColumnStatistics {
        let database = try fixture.open()
        let table = try await database.table("t")
        let query = try BrowseQuery(table, spec: QuerySpec(table: table.ref, filters: filters))
        return try await database.columnStatistics(query, column: column, limit: limit)
    }

    @Test func summarizesAMixedColumn() async throws {
        defer { fixture.remove() }
        let score = try await statistics("score")
        #expect(score.rows == 8 && score.isComplete)
        #expect(score.nulls == 1)
        #expect(score.distinct == 6)
        #expect(score.storageClasses == [.integer: 5, .text: 1, .blob: 1])
        #expect(score.minimum == 1.databaseValue)
        #expect(score.maximum == Data([0, 255]).databaseValue)
        #expect(score.mean == 13.0 / 5)
        // Integers spanning 1...5 get a bin each.
        #expect(score.histogram.map(\.count) == [1, 2, 1, 0, 1])
        #expect(score.histogram.map(\.lower) == [1, 2, 3, 4, 5])
        #expect(score.frequent.first == .init(value: 2.databaseValue, count: 2))
        #expect(score.shortest == 2 && score.longest == 4)
    }

    @Test func binsRealsIntoTwentyRanges() async throws {
        defer { fixture.remove() }
        let ratio = try await statistics("ratio")
        #expect(ratio.histogram.count == 20)
        #expect(ratio.histogram.reduce(0) { $0 + $1.count } == 7)
        #expect(ratio.histogram.prefix(3).map(\.count) == [1, 0, 1])  // 0.0, then 1.0 in [1.0, 1.5)
        #expect(ratio.histogram.last?.count == 2)  // 9.9 and 10.0, the maximum in the last bin
        #expect(ratio.frequent.isEmpty)  // every value differs
    }

    @Test func respectsFiltersLimitsAndCollation() async throws {
        defer { fixture.remove() }
        let tag = try await statistics("tag")
        #expect(tag.distinct == 3)  // x, y and z under NOCASE
        #expect(tag.frequent.map(\.count) == [3, 3, 1])

        let filtered = try await statistics("label", filters: [Filter(column: "score", .equals, "2")])
        #expect(filtered.rows == 2 && filtered.distinct == 1)

        let none = try await statistics("label", filters: [Filter(column: "score", .equals, "nothing")])
        #expect(none.rows == 0 && none.minimum == nil && none.maximum == nil)

        let first = try await statistics("label", limit: 3)
        #expect(first.rows == 3 && !first.isComplete)
        #expect(try await statistics("label", limit: 100).isComplete)
    }

    @Test func histogramSkipsInfinitiesAndUnplaceableRanges() async throws {
        defer { fixture.remove() }
        let extremes = try Fixture { db in
            try db.execute(
                sql: """
                    CREATE TABLE e(id INTEGER PRIMARY KEY, inf REAL, wide REAL, big INTEGER);
                    INSERT INTO e(inf, wide, big) VALUES
                        (9e999, -1e308, 9223372036854775807), (-9e999, 1e308, 9223372036854775806), (1.0, 0.0, 9223372036854775805),
                        (3.0, 0.0, 9223372036854775807);
                    """)
        }
        defer { extremes.remove() }
        let database = try extremes.open()
        let table = try await database.table("e")
        let query = try BrowseQuery(table, spec: QuerySpec(table: table.ref))

        let inf = try await database.columnStatistics(query, column: "inf", limit: nil)
        #expect(inf.histogram.count == 20)
        #expect(inf.histogram.reduce(0) { $0 + $1.count } == 2)  // 1.0 and 3.0; the infinities aren't placed

        let wide = try await database.columnStatistics(query, column: "wide", limit: nil)
        #expect(wide.histogram.isEmpty)  // the range overflows a Double
        #expect(wide.rows == 4)

        let big = try await database.columnStatistics(query, column: "big", limit: nil)
        #expect(big.histogram.map(\.count) == [1, 1, 2])
    }
}
