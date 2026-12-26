import GRDB
import Testing

@testable import SQLiteCore

@Suite struct SQLDiagnosticTests {
    private let database: SQLiteDatabase
    private let catalog: SQLCompletionCatalog

    init() async throws {
        let fixture = try Fixture { db in
            try db.execute(
                sql: """
                    CREATE TABLE authors(id INTEGER PRIMARY KEY, name TEXT, country TEXT);
                    CREATE TABLE books(id INTEGER PRIMARY KEY, title TEXT, author_id INTEGER REFERENCES authors, price REAL);
                    """)
        }
        database = try fixture.open()
        let schema = try await database.schema()
        catalog = SQLCompletionCatalog(names: schema.tables.map(\.name), describing: try await database.describeEach(schema.tables))
    }

    private func apply(_ fix: SQLDiagnostic.Fix, to sql: String) -> String {
        let range = String.Index(utf16Offset: fix.range.lowerBound, in: sql)..<String.Index(utf16Offset: fix.range.upperBound, in: sql)
        return sql.replacingCharacters(in: range, with: fix.text)
    }

    /// Each mistake, the text that's underlined, words from the message, and the SQL once it's fixed.
    @Test(arguments: [
        (
            "SELECT 1;\n\nSELECT * FROM books ORDER BY title\n\nSELECT * FROM authors", "SELECT", "needs a semicolon",
            "SELECT 1;\n\nSELECT * FROM books ORDER BY title;\n\nSELECT * FROM authors"
        ),
        ("SELECT id, title, FROM books", ",", "extra comma", "SELECT id, title FROM books"),
        ("SELECT * FORM books", "FORM", "Did you mean FROM?", "SELECT * FROM books"),
        ("SELECT title FORM books", "FORM", "Did you mean FROM?", "SELECT title FROM books"),
        ("SELCT * FROM books", "SELCT", "Did you mean SELECT?", "SELECT * FROM books"),
        ("SELECT * FROM books WHER id = 1", "WHER", "Did you mean WHERE?", "SELECT * FROM books WHERE id = 1"),
        ("SELECT count(*) FROM books GROUP title", "GROUP", "needs BY", "SELECT count(*) FROM books GROUP BY title"),
        ("SELECT (1)) FROM books", ")", "matching (", "SELECT (1) FROM books"),
        ("SELECT * FROM books WHERE id IN (1, 2", "(", "matching )", "SELECT * FROM books WHERE id IN (1, 2)"),
        ("SELECT titel FROM books", "titel", "Did you mean “title”?", "SELECT title FROM books"),
        ("SELECT b.titel FROM books b", "titel", "Did you mean “title”?", "SELECT b.title FROM books b"),
        ("SELECT * FROM boks", "boks", "Did you mean “books”?", "SELECT * FROM books"),
        ("SELECT id FROM books JOIN authors", "id", "books.id or authors.id", "SELECT books.id FROM books JOIN authors"),
        ("SELECT * FROM authors WHERE country = England", "England", "single quotation marks", "SELECT * FROM authors WHERE country = 'England'"),
        ("SELECT * FROM authors WHERE country = ‘England’", "‘England’", "straight", "SELECT * FROM authors WHERE country = 'England'"),
        ("SELECT cuont(*) FROM books", "cuont", "Did you mean “count”?", "SELECT count(*) FROM books"),
    ])
    func explainsAndFixes(sql: String, marked: String, message: String, fixed: String) async throws {
        let diagnostics = try await database.diagnose(sql, catalog: catalog)
        let diagnostic = try #require(diagnostics.first)
        #expect(diagnostics.count == 1)
        #expect(String(sql.utf16.dropFirst(diagnostic.range.lowerBound).prefix(diagnostic.range.count)) == marked)
        #expect(diagnostic.message.contains(message))
        #expect(apply(try #require(diagnostic.fix), to: sql) == fixed)
        #expect(try await database.diagnose(fixed, catalog: catalog).isEmpty)
    }

    @Test(arguments: [
        ("SELECT country FROM books", "country", "is a column of “authors”, which this statement doesn’t read"),
        ("SELECT authors.name FROM books", "authors", "Add it with JOIN"),
        ("SELECT x.name FROM books", "x", "Nothing in this statement is named “x”"),
        ("SELECT zebra FROM books", "zebra", "no column named “zebra” in “books”"),
        ("SELECT * FROM zebras", "zebras", "no table or view named “zebras”"),
        ("SELECT 'é', 'abc\nFROM books", "'abc", "closing '"),
        ("SELECT * FROM books WHERE count(*) > 1", "count", "Use HAVING"),
        ("SELECT * FROM books WHERE title = = 1", "=", "doesn’t fit here"),
        ("SELECT 'é'; SELECT id FROM books WHERE ORDER BY id", "ORDER", "missing between “WHERE” and “ORDER”"),
        ("SELECT length(1, 2)", "length", "too many or too few arguments"),
    ])
    func explains(sql: String, marked: String, message: String) async throws {
        let diagnostic = try #require(try await database.diagnose(sql, catalog: catalog).first)
        #expect(String(sql.utf16.dropFirst(diagnostic.range.lowerBound).prefix(diagnostic.range.count)) == marked)
        #expect(diagnostic.message.contains(message))
    }

    @Test func knowsAStatementThatIsntFinished() async throws {
        for sql in [
            "SELECT", "SELECT * FROM", "SELECT * FROM books WHERE", "SELECT (1", "SELECT title", "SELECT authors.name FROM books",
            "SELECT country FROM books",
        ] {
            #expect(try await database.diagnose(sql, catalog: catalog).map(\.isUnfinished) == [true])
        }
        #expect(try await database.diagnose("SELECT titel FROM books", catalog: catalog).map(\.isUnfinished) == [false])
        for sql in ["", "-- note", "SELECT 1", "PRAGMA table_info(books)", "PRAGMA nothing like this"] {
            #expect(try await database.diagnose(sql, catalog: catalog).isEmpty)
        }
    }
}
