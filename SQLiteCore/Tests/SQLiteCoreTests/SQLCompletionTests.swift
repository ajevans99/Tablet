import GRDB
import Testing

@testable import SQLiteCore

@Suite struct SQLCompletionTests {
    private let fixture: Fixture
    private let database: SQLiteDatabase
    private let catalog: SQLCompletionCatalog

    init() async throws {
        fixture = try Fixture { db in
            try db.execute(
                sql: """
                    CREATE TABLE authors(id INTEGER PRIMARY KEY, name TEXT, country TEXT);
                    CREATE TABLE books(id INTEGER PRIMARY KEY, title TEXT, author_id INTEGER REFERENCES authors, price REAL, "in print" INTEGER);
                    CREATE TABLE reviews(id INTEGER PRIMARY KEY, book_id INTEGER REFERENCES books(id), rating INTEGER);
                    INSERT INTO authors VALUES (1, 'Ada', 'England');
                    INSERT INTO books VALUES (1, 'Notes', 1, 12, 1), (2, 'Letters', 1, 8, 0);
                    """)
        }
        database = try fixture.open()
        let schema = try await database.schema()
        catalog = SQLCompletionCatalog(names: schema.tables.map(\.name), describing: try await database.describeEach(schema.tables))
    }

    /// Completions at the `|` in `sql`.
    private func completions(_ sql: String, _ style: SQLCompletionCatalog.Style = .menu) throws -> [SQLCompletion] {
        let cursor = try #require(sql.utf16.firstIndex(of: 0x7C)).utf16Offset(in: sql)
        return catalog.completions(in: sql.replacing("|", with: "", maxReplacements: 1), at: cursor, style: style)
    }

    private func labels(_ sql: String, _ style: SQLCompletionCatalog.Style = .menu) throws -> [String] {
        try completions(sql, style).map(\.label)
    }

    @Test(arguments: [
        ("|", ["SELECT", "WITH"]),
        ("SELECT * FROM |", ["authors", "books", "reviews"]),
        ("SELECT * FROM bo|", ["books"]),
        ("SELECT | FROM books", ["id", "title", "author_id", "price", "in print"]),
        ("SELECT au| FROM books", ["author_id"]),
        // In the middle of a word, and after its underscore first.
        ("SELECT id| FROM books", ["id", "author_id"]),
        ("SELECT pr| FROM books", ["price", "printf", "in print"]),
        ("SELECT b.| FROM books b", ["id", "title", "author_id", "price", "in print"]),
        ("SELECT authors.na|", ["name"]),
        // Columns of both tables are qualified when they'd be ambiguous.
        ("SELECT | FROM books b JOIN authors a ON 1", ["b.id", "title", "author_id", "price", "in print", "a.id", "name", "country", "b.", "a."]),
        ("SELECT * FROM books |", ["WHERE", "JOIN authors ON authors.id = books.author_id", "JOIN reviews ON reviews.book_id = books.id"]),
        ("SELECT * FROM books b JOIN |", ["authors ON authors.id = b.author_id", "reviews ON reviews.book_id = b.id", "authors"]),
        ("SELECT * FROM books b JOIN authors a |", ["ON"]),
        ("SELECT * FROM books b JOIN authors a ON |", ["a.id = b.author_id"]),
        ("SELECT * FROM books b JOIN authors a ON | WHERE 1", ["a.id = b.author_id"]),
        ("SELECT * FROM books WHERE price |", ["LIKE", "IN"]),
        ("SELECT * FROM books WHERE price > 1 |", ["AND", "OR", "GROUP BY", "ORDER BY", "LIMIT"]),
        ("SELECT * FROM books WHERE price BETWEEN 1 |", ["AND"]),
        ("SELECT * FROM books WHERE title IS |", ["NULL", "NOT NULL"]),
        ("SELECT * FROM books GROUP |", ["BY"]),
        ("SELECT * FROM books ORDER BY price |", ["DESC", "ASC", "LIMIT"]),
        ("SELECT CASE WHEN price > 1 |", ["THEN"]),
        // A clause that's already there isn't offered again.
        ("SELECT title | FROM books", ["AS"]),
        // Subqueries see their own tables first, then those around them.
        ("SELECT * FROM books WHERE EXISTS (SELECT 1 FROM reviews WHERE | )", ["id", "book_id", "rating", "books.id", "books.title"]),
        ("SELECT * FROM (SELECT id AS number, title FROM books) x WHERE |", ["number", "title"]),
        ("WITH cheap AS (SELECT b.*, 1 + 1 AS two FROM books b) SELECT * FROM |", ["cheap", "authors"]),
        ("WITH cheap(a, b) AS (SELECT 1, 2) SELECT | FROM cheap", ["a", "b"]),
        ("SELECT 1 FROM authors UNION SELECT | FROM reviews", ["id", "book_id", "rating"]),
        // Follows the case of the statement's keywords.
        ("select * from books wh|", ["where"]),
        ("SELECT * FROM books wh|", ["WHERE"]),
        ("SELECT 1; select | from reviews; SELECT 2", ["id", "book_id", "rating"]),
    ])
    func offersWhatFits(sql: String, first: [String]) throws {
        #expect(Array(try labels(sql).prefix(first.count)) == first)
    }

    @Test(arguments: [
        "SELECT 'a|", "SELECT 1 -- a|", "/* a|", "SELECT ti|tle FROM books", "SELECT title AS |", "SELECT * FROM books LIMIT |", "SELECT 12|3",
        "SELECT title| FROM books",
    ])
    func offersNothing(sql: String) throws {
        #expect(try labels(sql).isEmpty)
    }

    @Test func quotesNamesAndReplacesWhatWasTyped() throws {
        let bare = try #require(try completions("SELECT in p|").first { $0.label == "in print" } ?? completions("SELECT pri| FROM books").last)
        #expect(bare.text == "\"in print\" ")
        // A space follows at the end of the SQL or of a line, but not where there's something already.
        #expect(try completions("SELECT * FROM au|").first?.text == "authors ")
        #expect(try completions("SELECT * FROM au|\nWHERE 1").first?.text == "authors ")
        #expect(try completions("SELECT ti|, id FROM books").first?.text == "title")
        #expect(try completions("SELECT max(ti|) FROM books").first?.text == "title")
        #expect(try completions("SELECT cou| FROM books").first?.text == "count(")
        let quoted = try #require(try completions("SELECT \"in| FROM books").first)
        #expect(quoted.text == "\"in print\"")
        #expect(quoted.replacing == 7..<10)
    }

    /// Half-written SQL is what the editor has most of the time.
    @Test(arguments: [
        "WITH a(b) AS (SELECT 1), c AS (SELECT * FROM a) SELECT CASE WHEN x IS NOT NULL THEN 'é' ELSE \"q\"\"r\" END FROM (c JOIN a USING (b)), json_each('[]') j;",
        "SELECT )) FROM ( JOIN ON . , WHERE IN (((; END END UNION SELECT a. FROM b. c AS ORDER BY OVER (PARTITION",
        "select count(distinct x) filter (where y) over (order by z rows between 1 preceding and current row) from [t 1] /* c */ -- d",
    ])
    func acceptsTheCursorAnywhere(sql: String) {
        for end in 0...sql.utf16.count {
            guard let index = sql.utf16.index(sql.startIndex, offsetBy: end).samePosition(in: sql) else { continue }
            for style in [SQLCompletionCatalog.Style.menu, .taps] {
                for text in [sql, String(sql[..<index])] {
                    for completion in catalog.completions(in: text, at: end, style: style) {
                        #expect(completion.replacing.lowerBound <= end && completion.replacing.upperBound <= text.utf16.count)
                    }
                }
            }
            let formatted = SQLFormatter.format(String(sql[..<index]))
            #expect(SQLFormatter.format(formatted) == formatted)
        }
    }

    /// What tapping the completions with these labels writes. `⌨` marks text that's typed.
    private func tap(_ taps: [String], from start: String = "") throws -> String {
        var sql = start
        for tap in taps {
            let offered = catalog.completions(in: sql, at: sql.utf16.count, style: .taps)
            guard let completion = offered.first(where: { $0.label == tap }) else {
                // Not offered, so it's typed.
                #expect(tap.hasPrefix("⌨"), "“\(tap)” isn’t offered after “\(sql)”: \(offered.map(\.label))")
                sql += tap.dropFirst()
                continue
            }
            let range =
                String.Index(utf16Offset: completion.replacing.lowerBound, in: sql)..<String.Index(utf16Offset: completion.replacing.upperBound, in: sql)
            sql.replaceSubrange(range, with: completion.text)
        }
        return sql
    }

    @Test func tapsWriteAWholeQuery() async throws {
        let sql = try tap([
            "SELECT", "title", ",", "count", "*", ")", "FROM", "books", "JOIN authors", "WHERE", "country", "=",
            "'", "⌨England", "'", "AND", "price", ">", "⌨5", "GROUP BY", "title", "ORDER BY", "price", "DESC", "LIMIT", "⌨3",
        ])
        #expect(
            sql == """
                SELECT title, count(*) FROM books JOIN authors ON authors.id = books.author_id WHERE country = 'England' AND price > 5 \
                GROUP BY title ORDER BY price DESC LIMIT 3
                """)
        let query = try await database.describeQuery(sql, name: "Query")
        #expect(query.description.columns.map(\.name) == ["title", "count(*)"])
    }

    /// Once a word is complete, what follows it is offered, with the space it needs.
    @Test func tapsContinueAfterACompleteWord() throws {
        #expect(try tap(["FROM", "books"], from: "SELECT title") == "SELECT title FROM books ")
        #expect(try tap([",", "price"], from: "SELECT title") == "SELECT title, price ")
        #expect(try tap(["books"], from: "SELECT * FROM") == "SELECT * FROM books ")
        #expect(try tap(["WHERE"], from: "SELECT * FROM books b") == "SELECT * FROM books b WHERE ")
        #expect(try tap(["FROM"], from: "SELECT count(*)") == "SELECT count(*) FROM ")
    }
}
