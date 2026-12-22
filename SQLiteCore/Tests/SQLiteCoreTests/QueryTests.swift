import Foundation
import GRDB
import Testing

@testable import SQLiteCore

@Suite struct QueryTests {
    private func makeFixture() throws -> Fixture {
        try Fixture { db in
            try db.execute(
                sql: """
                    CREATE TABLE customers(id INTEGER PRIMARY KEY, name TEXT);
                    CREATE TABLE orders(id INTEGER PRIMARY KEY, customer_id INTEGER REFERENCES customers(id), placed DATETIME, total REAL);
                    INSERT INTO customers VALUES (1, 'Ada'), (2, 'Grace'), (3, 'Edsger');
                    INSERT INTO orders VALUES (10, 1, '2026-01-01', 5.5), (11, 2, '2026-01-02', 12), (12, 1, NULL, 30);
                    """)
        }
    }

    @Test func splitsStatementsOutsideStringsAndComments() {
        let sql = "SELECT ';' AS a; -- one; two\nSELECT \"x;y\" FROM [t;u] /* ; */ ;\n\n  ;  -- only a comment\nVALUES (1)"
        let statements = SQLScript.statements(in: sql).map { String(sql[$0]) }
        #expect(statements == ["SELECT ';' AS a", "SELECT \"x;y\" FROM [t;u] /* ; */", "VALUES (1)"])
        #expect(SQLScript.firstKeyword(of: "  -- note\n/* more */ select 1") == "SELECT")

        let script = "SELECT 1;\nSELECT 2;\n"
        func statement(atOffset offset: Int) -> String? {
            SQLScript.statement(at: script.index(script.startIndex, offsetBy: offset), in: script).map { String(script[$0]) }
        }
        #expect(statement(atOffset: 3) == "SELECT 1")
        #expect(statement(atOffset: 9) == "SELECT 1")  // just after the first semicolon
        #expect(statement(atOffset: 12) == "SELECT 2")
        #expect(statement(atOffset: script.count) == "SELECT 2")
    }

    @Test func queryRowsBrowseSortAndFilterLikeAView() async throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let database = try fixture.open()
        let prepared = try await database.describeQuery(
            "SELECT o.id, o.placed, o.total, o.total * 2, c.id FROM orders o JOIN customers c ON c.id = o.customer_id -- note\n;",
            name: "Totals"
        )
        let description = prepared.description
        #expect(description.summary.kind == .query)
        #expect(description.rowKey == .none)
        #expect(!prepared.isSnapshot)
        #expect(description.columns.map(\.name) == ["id", "placed", "total", "o.total * 2", "id:1"])
        #expect(description.columns.map(\.declaredType) == ["INTEGER", "DATETIME", "REAL", "", "INTEGER"])

        let sorted = try BrowseQuery(description, spec: QuerySpec(table: description.ref, sort: [SortSpec(column: "id", ascending: false)]))
        #expect(ints(try await database.browseAll(sorted, pageSize: 2)) == [12, 11, 10])
        let filtered = try BrowseQuery(
            description, spec: QuerySpec(table: description.ref, filters: [Filter(column: "id:1", .equals, "1")]))
        #expect(ints(try await database.browseAll(filtered, pageSize: 10)) == [10, 12])
        #expect(try await database.exactRowCount(description.ref) == 3)
        #expect(try await database.estimatedRowCount(description) == .unknown)
    }

    @Test func columnsReadFromATableKeepItsForeignKeys() async throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let database = try fixture.open()
        let aliased = try await database.describeQuery("SELECT id, customer_id AS who FROM orders", name: "Q").description
        #expect(aliased.foreignKeys.map(\.originColumns) == [["who"]])
        #expect(aliased.foreignKeys.first?.destinationTable == "customers")

        let computed = try await database.describeQuery("SELECT customer_id + 0 FROM orders", name: "Q").description
        #expect(computed.foreignKeys.isEmpty)
        let selfJoin = try await database.describeQuery(
            "SELECT a.customer_id, b.customer_id FROM orders a JOIN orders b ON a.id = b.id", name: "Q"
        ).description
        #expect(selfJoin.foreignKeys.isEmpty)
    }

    @Test func refusesStatementsThatWriteOrReturnNothing() async throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let database = try fixture.open()
        func failure(_ sql: String) async -> SQLiteCoreError? {
            do {
                _ = try await database.describeQuery(sql, name: "Q")
                return nil
            } catch {
                return error as? SQLiteCoreError
            }
        }
        #expect(await failure("DELETE FROM orders") == .notReadOnly("DELETE"))
        #expect(await failure("INSERT INTO customers VALUES (9, 'x') RETURNING *") == .notReadOnly("INSERT"))
        #expect(await failure("BEGIN") == .noRows("BEGIN"))
        #expect(await failure("SELECT 1; SELECT 2") == .multipleStatements)
        #expect(await failure("  -- nothing\n;") == .emptyQuery)
        #expect(await failure("PRAGMA user_version = 3") == .pragmaUnavailable(name: "user_version", reason: "it changes a setting."))
        if case .pragmaUnavailable(let name, _) = await failure("PRAGMA case_sensitive_like") {
            #expect(name == "case_sensitive_like")
        } else {
            Issue.record("A pragma without a table-valued form should be refused")
        }
        if case .sqlite(_, let message) = await failure("SELEC 1") {
            #expect(message.contains("syntax error"))
        } else {
            Issue.record("A syntax error should come back as SQLite's message")
        }
    }

    @Test func pragmasRunAsTheirTableValuedFunctions() async throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let database = try fixture.open()
        for sql in ["PRAGMA table_info(orders)", "pragma main.table_info('orders');", "PRAGMA table_info(\"orders\") -- columns"] {
            let description = try await database.describeQuery(sql, name: "Q").description
            #expect(description.columns.map(\.name).starts(with: ["cid", "name", "type"]))
            let rows = try await database.browseAll(BrowseQuery(description), pageSize: 10)
            #expect(rows.map { String.fromDatabaseValue($0[1].value) } == ["id", "customer_id", "placed", "total"])
        }
    }

    @Test func explainIsKeptAsASnapshot() async throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let database = try fixture.open()
        let prepared = try await database.describeQuery("EXPLAIN QUERY PLAN SELECT * FROM orders WHERE id = 10", name: "Plan")
        #expect(prepared.isSnapshot)
        #expect(!prepared.isTruncated)
        #expect(prepared.description.columns.map(\.name) == ["id", "parent", "notused", "detail"])
        let rows = try await database.browseAll(BrowseQuery(prepared.description), pageSize: 10)
        #expect(rows.first.flatMap { String.fromDatabaseValue($0[3].value) }?.contains("orders") == true)
    }

    @Test func snapshotLiteralsReadBackAsTheSameValues() throws {
        let values: [DatabaseValue] = [
            .null, 42.databaseValue, Int64.min.databaseValue, 0.1.databaseValue, 3.0.databaseValue, 1e-300.databaseValue,
            "it's".databaseValue, "".databaseValue, Data([0, 1, 0xFE]).databaseValue,
        ]
        let queue = try DatabaseQueue()
        try queue.read { db in
            for value in values {
                let read = try DatabaseValue.fetchOne(db, sql: "SELECT \(QueryIntrospection.literal(value))")
                #expect(read == value, "\(QueryIntrospection.literal(value))")
            }
        }
    }
}
