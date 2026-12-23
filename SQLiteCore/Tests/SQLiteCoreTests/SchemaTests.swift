import Foundation
import GRDB
import Testing

@testable import SQLiteCore

/// What the Structure tab shows: definitions, indexes and triggers.
@Suite struct SchemaTests {
    @Test func structureIncludesIndexAndTriggerStatements() async throws {
        let fixture = try Fixture { db in
            try db.execute(
                sql: """
                    CREATE TABLE orders (id INTEGER PRIMARY KEY, code TEXT UNIQUE, total REAL, note TEXT);
                    CREATE INDEX orders_total ON orders(total DESC) WHERE total > 0;
                    CREATE TABLE log (id INTEGER PRIMARY KEY, message TEXT);
                    CREATE TRIGGER orders_audit AFTER INSERT ON orders BEGIN
                        INSERT INTO log (message) VALUES ('added ' || new.code);
                    END;
                    CREATE VIEW big_orders AS SELECT * FROM orders WHERE total > 100;
                    CREATE TRIGGER big_orders_insert INSTEAD OF INSERT ON big_orders BEGIN
                        INSERT INTO orders (code, total) VALUES (new.code, new.total);
                    END;
                    """)
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let schema = try await database.schema()

        let orders = try await database.structure(of: try #require(schema.tables.first { $0.name == "orders" }))
        #expect(orders.sql?.hasPrefix("CREATE TABLE orders") == true)
        #expect(orders.triggers.map(\.name) == ["orders_audit"])
        #expect(orders.triggers.first?.sql.contains("AFTER INSERT ON orders") == true)
        let indexes = try #require(orders.table?.indexes)
        #expect(indexes.map(\.name) == ["orders_total", "sqlite_autoindex_orders_1"])
        #expect(indexes[0].sql == "CREATE INDEX orders_total ON orders(total DESC) WHERE total > 0")
        #expect(indexes[0].isPartial)
        #expect(indexes[1].sql == nil)
        #expect(indexes[1].origin == "u")
        #expect(orders.module == nil)

        let view = try await database.structure(of: try #require(schema.views.first))
        #expect(view.sql?.hasPrefix("CREATE VIEW big_orders") == true)
        #expect(view.triggers.map(\.name) == ["big_orders_insert"])
        #expect(view.table?.indexes == [])
    }

    /// Connections share descriptions until the schema changes, then read them again.
    @Test func descriptionsFollowSchemaChanges() async throws {
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE t(id INTEGER PRIMARY KEY, a TEXT); CREATE TABLE u(x)")
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let background = try database.makeBackgroundConnection()
        let t = try #require(try await database.schema().tables.first { $0.name == "t" })
        #expect(try await database.describe(t).columns.map(\.name) == ["id", "a"])

        let writer = try DatabaseQueue(path: fixture.url.path)
        try await writer.write { db in try db.execute(sql: "ALTER TABLE t ADD COLUMN b INTEGER") }
        try writer.close()

        #expect(try await background.describe(t).columns.map(\.name) == ["id", "a", "b"])
        #expect(try await database.describe(t).columns.map(\.name) == ["id", "a", "b"])
    }

    @Test func describeEachLeavesOutTablesSQLiteCantDescribe() async throws {
        let fixture = try Fixture { db in
            try db.execute(
                sql: """
                    CREATE TABLE a(x); CREATE TABLE gone(y); CREATE VIEW broken AS SELECT y FROM gone; CREATE TABLE b(z);
                    DROP TABLE gone;
                    """)
        }
        defer { fixture.remove() }
        let database = try fixture.open()
        let schema = try await database.schema()
        let described = try await database.describeEach(schema.tables + schema.views)
        #expect(described.map(\.ref.name) == ["a", "b"])
    }
}
