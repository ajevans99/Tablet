import Foundation
import GRDB
import Testing

@testable import SQLiteCore

struct SchemaGraphTests {
    @Test func readsTablesColumnsAndResolvedKeys() async throws {
        let fixture = try Fixture { db in
            try db.execute(
                sql: """
                    CREATE TABLE authors(id INTEGER PRIMARY KEY, name TEXT NOT NULL);
                    CREATE TABLE books(id INTEGER PRIMARY KEY, author_id INTEGER REFERENCES AUTHORS, title TEXT);
                    CREATE TABLE editions(isbn TEXT, printing INTEGER, PRIMARY KEY(isbn, printing)) WITHOUT ROWID;
                    CREATE TABLE copies(isbn TEXT, printing INTEGER, FOREIGN KEY(isbn, printing) REFERENCES editions(ISBN, printing));
                    CREATE TABLE orphans(ref INTEGER REFERENCES nowhere(id));
                    CREATE TABLE seq(id INTEGER PRIMARY KEY AUTOINCREMENT);
                    CREATE VIEW titles AS SELECT title FROM books;
                    CREATE VIRTUAL TABLE notes USING fts5(body);
                    CREATE TABLE "É"(id INTEGER PRIMARY KEY);
                    CREATE TABLE "é"(id INTEGER PRIMARY KEY);
                    CREATE TABLE accents(e INTEGER REFERENCES "é");
                    """)
        }
        defer { fixture.remove() }
        let graph = try await fixture.open().schemaGraph()
        #expect(graph.tables.map(\.name) == ["accents", "authors", "books", "copies", "editions", "orphans", "seq", "É", "é"])
        let authors = try #require(graph.tables.first { $0.name == "authors" })
        #expect(authors.columns == [.init(name: "id", type: "INTEGER", primaryKeyPosition: 1), .init(name: "name", type: "TEXT", isNotNull: true)])
        #expect(
            graph.edges == [
                .init(from: "accents", fromColumns: ["e"], to: "é", toColumns: ["id"]),
                .init(from: "books", fromColumns: ["author_id"], to: "authors", toColumns: ["id"]),
                .init(from: "copies", fromColumns: ["isbn", "printing"], to: "editions", toColumns: ["isbn", "printing"]),
            ])
    }

    private static func box(_ table: SchemaGraph.Table) -> CGSize { CGSize(width: 100, height: 20 + 10 * CGFloat(table.columns.count)) }

    private static func graph(_ tables: [String], _ edges: [(String, String)]) -> SchemaGraph {
        SchemaGraph(
            tables: tables.map { SchemaGraph.Table(name: $0, columns: [.init(name: "id", type: "")]) },
            edges: edges.enumerated().map { .init(from: $1.0, fromColumns: ["id"], to: $1.1, toColumns: ["id"], key: $0) })
    }

    @Test func placesTablesRightOfTheTablesTheyReferTo() {
        let graph = Self.graph(["a", "b", "c", "d"], [("b", "a"), ("c", "b"), ("d", "a"), ("c", "a")])
        let layout = DiagramLayout(graph: graph, size: Self.box)
        let x = layout.frames.mapValues(\.minX)
        #expect(x["a"]! < x["b"]!)
        #expect(x["b"]! < x["c"]!)
        #expect(x["a"]! < x["d"]!)
        #expect(x["d"] == x["b"])
    }

    @Test func survivesCyclesAndSelfReferences() {
        let graph = Self.graph(["a", "b", "c"], [("a", "b"), ("b", "c"), ("c", "a"), ("a", "a")])
        let layout = DiagramLayout(graph: graph, size: Self.box)
        #expect(layout.frames.count == 3)
        #expect(Set(layout.frames.values.map(\.minX)).count == 3)
    }

    @Test func framesNeverOverlapAndFitTheSize() {
        let names = (0..<30).map { "t\($0)" }
        var edges: [(String, String)] = []
        for i in 1..<20 { edges.append((names[i], names[(i - 1) / 3])) }
        edges.append((names[21], names[22]))
        let layout = DiagramLayout(graph: Self.graph(names, edges), size: Self.box)
        let frames = Array(layout.frames.values)
        #expect(frames.count == 30)
        for (i, a) in frames.enumerated() {
            #expect(a.minX >= 0 && a.minY >= 0 && a.maxX <= layout.size.width && a.maxY <= layout.size.height)
            for b in frames[(i + 1)...] { #expect(!a.intersects(b)) }
        }
        // The isolated tables come after (below) both groups.
        let isolated = (names[20...20] + names[23...]).compactMap { layout.frames[$0]?.minY }
        let grouped = (names[..<20] + names[21...22]).compactMap { layout.frames[$0]?.maxY }
        #expect(isolated.min()! > grouped.max()!)
    }
}
