import Foundation
import GRDB
import Testing

@testable import SQLiteCore

struct ReferencesTests {
    let fixture: Fixture

    init() throws {
        fixture = try Fixture { db in
            try db.execute(
                sql: """
                    CREATE TABLE customers(id INTEGER PRIMARY KEY, name TEXT);
                    CREATE TABLE orders(id INTEGER PRIMARY KEY, customer_id INTEGER REFERENCES Customers(id));
                    CREATE INDEX orders_customer ON orders(customer_id);
                    CREATE TABLE invoices(id INTEGER PRIMARY KEY, buyer INTEGER REFERENCES customers);
                    CREATE TABLE employees(id INTEGER PRIMARY KEY, manager_id INTEGER REFERENCES employees(id));
                    CREATE TABLE editions(isbn TEXT, printing INTEGER, PRIMARY KEY(isbn, printing)) WITHOUT ROWID;
                    CREATE TABLE copies(id INTEGER PRIMARY KEY, isbn TEXT, printing INTEGER,
                        FOREIGN KEY(isbn, printing) REFERENCES editions);
                    CREATE TABLE codes(code TEXT PRIMARY KEY);
                    CREATE TABLE uses(code TEXT REFERENCES codes(code));
                    CREATE TABLE tags(Name TEXT COLLATE NOCASE UNIQUE);
                    CREATE TABLE taggings(tag TEXT REFERENCES tags(NAME));
                    CREATE INDEX taggings_tag ON taggings(tag);
                    CREATE VIEW big_orders AS SELECT * FROM orders;
                    INSERT INTO customers VALUES (1, 'Ada'), (2, 'Grace'), (3, 'Nobody');
                    INSERT INTO orders(customer_id) VALUES (1), (1), (1), (1), (1), (2), (NULL);
                    INSERT INTO invoices(buyer) VALUES (2);
                    INSERT INTO employees VALUES (1, NULL), (2, 1), (3, 1);
                    INSERT INTO editions VALUES ('978', 1), ('978', 2);
                    INSERT INTO copies(isbn, printing) VALUES ('978', 1), ('978', 1), ('978', 2);
                    INSERT INTO codes VALUES ('007');
                    INSERT INTO uses VALUES ('007'), ('007');
                    INSERT INTO tags VALUES ('Swift');
                    INSERT INTO taggings VALUES ('swift'), ('SWIFT'), ('Swift');
                    """)
        }
    }

    private func count(
        _ database: SQLiteDatabase, _ incoming: IncomingForeignKey, to destination: String,
        row values: [String: DatabaseValue], limit: Int = 1001
    ) async throws -> Int? {
        let table = try await database.table(destination)
        guard let filters = incoming.filters(referringTo: { values[$0] }, in: table) else { return nil }
        let source = try await database.table(incoming.table.name)
        let query = try BrowseQuery(source, spec: QuerySpec(table: source.ref, filters: filters))
        return try await database.countRows(query, limit: limit)
    }

    @Test func findsKeysInEveryTableThatReferToATable() async throws {
        defer { fixture.remove() }
        let database = try fixture.open()
        let keys = try await database.incomingForeignKeys(to: "customers")
        #expect(keys.map(\.name) == ["invoices.buyer", "orders.customer_id"])
        #expect(keys.map(\.key.destinationColumns) == [[nil], ["id"]])
        #expect(try await database.incomingForeignKeys(to: "employees").map(\.name) == ["employees.manager_id"])
        #expect(try await database.incomingForeignKeys(to: "editions").map(\.name) == ["copies (isbn, printing)"])
        #expect(try await database.incomingForeignKeys(to: "orders").isEmpty)
        let customers = try #require(try await database.schema().tables.first { $0.name == "customers" })
        #expect(try await database.structure(of: customers).referencedBy.map(\.name) == ["invoices.buyer", "orders.customer_id"])
    }

    @Test func countsReferringRowsUpToALimit() async throws {
        defer { fixture.remove() }
        let database = try fixture.open()
        let keys = try await database.incomingForeignKeys(to: "customers")
        let orders = try #require(keys.first { $0.table.name == "orders" })
        let invoices = try #require(keys.first { $0.table.name == "invoices" })
        #expect(try await count(database, orders, to: "customers", row: ["id": 1.databaseValue]) == 5)
        #expect(try await count(database, orders, to: "customers", row: ["id": 1.databaseValue], limit: 3) == 3)
        #expect(try await count(database, orders, to: "customers", row: ["id": 3.databaseValue]) == 0)
        // A key declared without columns refers to the primary key.
        #expect(try await count(database, invoices, to: "customers", row: ["id": 2.databaseValue]) == 1)
        // No row refers to a NULL.
        #expect(try await count(database, orders, to: "customers", row: ["id": .null]) == nil)
        #expect(try await count(database, orders, to: "customers", row: [:]) == nil)
    }

    @Test func countsMultiColumnAndSelfReferences() async throws {
        defer { fixture.remove() }
        let database = try fixture.open()
        let copies = try #require(try await database.incomingForeignKeys(to: "editions").first)
        let first: [String: DatabaseValue] = ["isbn": "978".databaseValue, "printing": 1.databaseValue]
        #expect(try await count(database, copies, to: "editions", row: first) == 2)
        let managers = try #require(try await database.incomingForeignKeys(to: "employees").first)
        #expect(try await count(database, managers, to: "employees", row: ["id": 1.databaseValue]) == 2)
        #expect(try await count(database, managers, to: "employees", row: ["id": 2.databaseValue]) == 0)
    }

    @Test func matchesTextKeysAsStored() async throws {
        defer { fixture.remove() }
        let database = try fixture.open()
        let uses = try #require(try await database.incomingForeignKeys(to: "codes").first)
        #expect(try await count(database, uses, to: "codes", row: ["code": "007".databaseValue]) == 2)
        #expect(try await count(database, uses, to: "codes", row: ["code": 7.databaseValue]) == 0)
    }

    @Test func comparesWithTheReferencedColumnsCollation() async throws {
        defer { fixture.remove() }
        let database = try fixture.open()
        let taggings = try #require(try await database.incomingForeignKeys(to: "tags").first)
        let tags = try await database.table("tags")
        #expect(taggings.key.resolvedDestinationColumns(in: tags) == ["Name"])
        let filters = try #require(taggings.filters(referringTo: { $0 == "Name" ? "Swift".databaseValue : nil }, in: tags))
        #expect(filters.map(\.collation) == ["NOCASE"])
        #expect(try await count(database, taggings, to: "tags", row: ["Name": "Swift".databaseValue]) == 3)
        let source = try await database.table("taggings")
        #expect(!source.canLookUp("tag", collation: "NOCASE"))
        #expect(source.canLookUp("TAG"))
    }
}

struct RowLabelTests {
    private func label(_ row: KeyValuePairs<String, String?>, key: String = "id") -> String? {
        RowLabel.text(for: row.map { Cell(value: $0.value.databaseValue) }, columns: row.map(\.key), excluding: [key])
    }

    @Test func namesARowByItsName() {
        #expect(label(["title": "Countess", "name": "Ada", "last_name": "Lovelace"]) == "Ada")
        #expect(label(["title": "Emma", "publisher_name": "John Murray"]) == "Emma")
        #expect(label(["id": "7", "ContactTitle": "Buyer", "CompanyName": "Exotic Liquids", "ContactName": "Charlotte"]) == "Exotic Liquids")
        #expect(label(["TerritoryID": "32859", "TerritoryDescription": "Orlando"], key: "TerritoryID") == "Orlando")
    }

    @Test func joinsAPersonsNames() {
        #expect(label(["LastName": "Leverling", "FirstName": "Janet", "Title": "Sales Representative"]) == "Janet Leverling")
        #expect(label(["last_name": "Leverling", "first_name": nil, "title": "Sales Representative"]) == "Leverling")
    }

    @Test func givesOtherTextWithItsColumn() {
        #expect(label(["id": "7", "name": nil, "email": " ", "country": "England", "city": "London"]) == "country: England")
        // The key would only repeat the value that refers to the row.
        #expect(label(["setting_name": "theme", "value": "dark"], key: "Setting_Name") == "value: dark")
        #expect(label(["id": "7", "name": nil]) == nil)
    }
}
