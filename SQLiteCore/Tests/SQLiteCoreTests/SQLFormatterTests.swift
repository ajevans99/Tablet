import Testing

@testable import SQLiteCore

@Suite struct SQLFormatterTests {
    @Test(arguments: [
        // Short clauses stay on a line each.
        (
            "select b.title,a.name from books b join authors a on a.id=b.author_id where price>10 order by price desc limit 5;",
            """
            SELECT b.title, a.name
            FROM books b
            JOIN authors a ON a.id = b.author_id
            WHERE price > 10
            ORDER BY price DESC
            LIMIT 5;
            """
        ),
        // Long ones split at commas and conditions, but not at the AND of a BETWEEN.
        (
            """
            select books.title, authors.name as author, avg(reviews.rating) as rating from books left outer join reviews
            on reviews.book_id = books.id where books.published between 1900 and 1950 and authors.country = 'England' or 1
            """,
            """
            SELECT
              books.title,
              authors.name AS author,
              avg(reviews.rating) AS rating
            FROM books
            LEFT OUTER JOIN reviews ON reviews.book_id = books.id
            WHERE books.published BETWEEN 1900 AND 1950
              AND authors.country = 'England'
              OR 1
            """
        ),
        // Subqueries, WITH, CASE and windows.
        (
            """
            with recent as (select id, author_id from books where published > 1950 and price < 20 and in_print = 1), x as (select 1)
            select case when price > 20 then 'expensive' when price > 10 then 'fair' else 'cheap' end as band,
            row_number() over (partition by author_id order by price desc) from recent where id in (select 1) union all select 1, 2
            """,
            """
            WITH recent AS (
              SELECT id, author_id
              FROM books
              WHERE published > 1950 AND price < 20 AND in_print = 1
            ),
            x AS (SELECT 1)
            SELECT
              CASE
                WHEN price > 20 THEN 'expensive'
                WHEN price > 10 THEN 'fair'
                ELSE 'cheap'
              END AS band,
              row_number() OVER (
                PARTITION BY author_id
                ORDER BY price DESC
              )
            FROM recent
            WHERE id IN (SELECT 1)
            UNION ALL
            SELECT 1, 2
            """
        ),
        // Names that are also keywords keep their case, and signs stay with their numbers.
        (
            "select t.key, desc, left, count( * ) as total, - 1, 2 - -1, 1e-5, - - 1, a is not distinct from b from [my table] t order by desc desc",
            """
            SELECT
              t.key,
              desc,
              left,
              count(*) AS total,
              -1,
              2 - -1,
              1e-5,
              - -1,
              a IS NOT DISTINCT FROM b
            FROM [my table] t
            ORDER BY desc DESC
            """
        ),
        // Comments stay where they were, and nothing joins them.
        (
            "-- Top\nselect a -- first\n, b /* second */, c\n-- where from\nfrom t -- table\nwhere a = 1 -- last",
            """
            -- Top
            SELECT
              a, -- first
              b, /* second */
              c
            -- where from
            FROM t -- table
            WHERE a = 1 -- last
            """
        ),
        // Statements are apart, and those that aren't queries are left alone.
        (
            "pragma   table_info(t) ; select 1;;select (2;\n-- end",
            "pragma   table_info(t) ;\n\nSELECT 1;\n\nselect (2;\n\n-- end"
        ),
        ("select 'it''s   fine", "select 'it''s   fine"),
    ])
    func laysOutQueries(sql: String, formatted: String) {
        #expect(SQLFormatter.format(sql) == formatted)
        #expect(SQLFormatter.format(formatted) == formatted)
    }

    @Test(arguments: [
        "SELECT a -- x\n, -- y\n b FROM t",
        "SELECT /* a */ a\n/* b */ + b -- c\n -- d\n FROM /* e */ t WHERE x IN (1, -- one\n 2) -- f\n;",
        "WITH a(b, c) AS MATERIALIZED (VALUES (1, 2)) SELECT * FROM a, json_each('[1]') j WHERE j.value ->> '$.x' <> ?1 AND NOT EXISTS (SELECT 1)",
        "EXPLAIN QUERY PLAN SELECT sum(x) FILTER (WHERE y > 1) OVER (ORDER BY z ROWS BETWEEN 1 PRECEDING AND CURRENT ROW) FROM t",
        "SELECT CAST(a AS INTEGER), x'00FF', a.\"b c\", \"d\"\"e\", :name, coalesce(aaaaaaaaaaaaaaaaaaaaaaa, bbbbbbbbbbbbbbbbbbbbbbbbbbbbb, cccccccc) FROM t",
        "SELECT 1\r\nFROM t -- note\r\nWHERE a = 'x\r\ny' GROUP BY 1 HAVING count(*) > 1 WINDOW w AS (PARTITION BY a)",
        "SELECT 1 UNION -- why\nSELECT 2 LIMIT 1 OFFSET 2",
    ])
    func changesOnlySpaceAndKeywords(sql: String) {
        func meaning(_ sql: String) -> [String] {
            SQLToken.tokens(in: sql).filter { $0.kind != .whitespace && $0.kind != .comment }
                .map { $0.kind == .keyword ? $0.text.uppercased() : String($0.text) }
        }
        func comments(_ sql: String) -> [Substring] { SQLToken.tokens(in: sql).filter { $0.kind == .comment }.map(\.text) }
        let formatted = SQLFormatter.format(sql)
        #expect(meaning(formatted) == meaning(sql))
        #expect(comments(formatted) == comments(sql))
        #expect(SQLFormatter.format(formatted) == formatted)
        // However it was laid out, it comes out the same.
        if !sql.contains("--"), !sql.contains("/*"), !sql.contains("'x") {
            #expect(SQLFormatter.format(sql.replacing(" ", with: "\n  ")) == formatted || sql.contains("b c"))
        }
    }

    @Test func keepsTheCursorByTheSameCharacter() {
        let sql = "select a,b from t where c=1"
        let formatted = SQLFormatter.format(sql)
        let cursor = SQLFormatter.cursor(sql.utf16.count - 4, in: sql, formattedAs: formatted)
        #expect(String(formatted.utf16.prefix(cursor)) == "SELECT a, b\nFROM t\nWHERE")
        #expect(SQLFormatter.cursor(sql.utf16.count, in: sql, formattedAs: formatted) == formatted.utf16.count)
    }
}
