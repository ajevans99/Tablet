import Foundation
import GRDB
import Testing

@testable import SQLiteCore

struct DatabasePreviewTests {
    @Test func listsTablesAndShowsTheFirstRows() async throws {
        let fixture = try Fixture(name: "people.sqlite") { db in
            try db.execute(
                sql: """
                    CREATE TABLE people(id INTEGER PRIMARY KEY, name TEXT, note TEXT, photo BLOB);
                    CREATE TABLE empty(x);
                    CREATE VIEW named AS SELECT name FROM people;
                    PRAGMA user_version = 3;
                    """)
            for i in 1...30 {
                try db.execute(
                    sql: "INSERT INTO people(name, note, photo) VALUES (?, ?, ?)",
                    arguments: ["<b>\(i)</b>", i == 1 ? "line one\nline two, and much more" : nil, i == 1 ? Data(count: 2_000) : nil])
            }
        }
        defer { fixture.remove() }

        let preview = try await DatabasePreview.read(fixture.url, limits: .init(rows: 5, textLength: 12))
        #expect(preview.fileName == "people.sqlite" && !preview.ignoresWAL && preview.coreDataEntities == nil)
        #expect(preview.tables.map(\.name) == ["empty", "people", "named"])
        #expect(preview.tables.map(\.kind) == [.table, .table, .view])
        #expect(preview.tables.map(\.rowCount) == [.exact(0), .estimated(30), .unknown])
        #expect(preview.tableCount == 2 && preview.viewCount == 1)

        // Neither the empty table nor the view is sampled.
        let sample = try #require(preview.samples.only)
        #expect(sample.table.name == "people" && sample.columns == ["id", "name", "note", "photo"])
        #expect(sample.rows.count == 5)
        #expect(sample.rows[0] == [.integer(1), .text("<b>1</b>", truncated: false), .text("line one\nlin", truncated: true), .blob(bytes: 2_000)])
        #expect(sample.rows[1][2] == .null)

        let html = preview.html()
        #expect(html.contains("<h1>people.sqlite</h1>"))
        #expect(html.contains("SQLite database · ") && html.contains(" · 2 tables, 1 view · user version 3"))
        #expect(html.contains("<td>&lt;b&gt;1&lt;/b&gt;</td>") && !html.contains("<b>1</b>"))
        #expect(html.contains("<td>line one⏎lin…</td>"))
        #expect(html.contains("Showing the first 5 of about 30 rows."))
        #expect(!html.contains("<script"))

        // A translated phrase is never interpreted as markup, even if a localization includes it.
        let localized = preview.html { phrase in
            switch phrase {
            case .database: "Base de datos <script>"
            case .name: "Nom & prénom"
            case .view: "<vue>"
            case .showing(let detail): "Affichage <\(detail)>"
            default: phrase.english
            }
        }
        #expect(localized.contains("Base de datos &lt;script&gt;"))
        #expect(localized.contains("<th>Nom &amp; prénom</th>"))
        #expect(localized.contains("&lt;vue&gt;"))
        #expect(localized.contains("Affichage &lt;the first 5 of about 30 rows&gt;"))
        #expect(localized.contains("<td>&lt;b&gt;1&lt;/b&gt;</td>"))
        #expect(!localized.contains("<script>") && !localized.contains("<vue>"))
        #expect(preview.html() == preview.html(localize: { $0.english }))
    }

    @Test func escapesMarkupJoinedToAPrependedMark() async throws {
        // U+0600 joins the "<" after it into one Character.
        let fixture = try Fixture { db in
            let table = "\u{600}<i>t".sqlIdentifier
            try db.execute(sql: "CREATE TABLE \(table)(\("\u{600}<i>c".sqlIdentifier))")
            try db.execute(sql: "INSERT INTO \(table) VALUES (?)", arguments: ["\u{600}<img src=x>"])
        }
        defer { fixture.remove() }
        let html = try await DatabasePreview.read(fixture.url).html()
        // Compared without the mark, since String.contains matches whole Characters.
        let unjoined = String(String.UnicodeScalarView(html.unicodeScalars.filter { $0 != "\u{600}" }))
        #expect(!unjoined.contains("<i>") && !unjoined.contains("<img"))
        #expect(unjoined.contains("&lt;i&gt;t") && unjoined.contains("&lt;img src=x&gt;"))
    }

    @Test func coreDataStoresShowTheirModel() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "DatabasePreviewTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "Library.sqlite")
        try CoreDataTests.makeStore(at: url)

        let preview = try await DatabasePreview.read(url)
        #expect(preview.coreDataEntities == 6)
        let titles = preview.tables.map { $0.title ?? $0.name }
        #expect(titles.prefix(3) == ["Author", "LibraryItem", "LibraryItem.tags"])
        // Core Data's own tables come last, and are never sampled.
        #expect(titles.suffix(3) == ["Z_METADATA", "Z_MODELCACHE", "Z_PRIMARYKEY"])
        #expect(preview.samples.map(\.table.name) == ["ZAUTHOR", "ZLIBRARYITEM", "ZSHELF", "ZTAG"])

        let authors = preview.samples[0]
        let born = try #require(authors.columns.firstIndex(of: "born"))
        #expect(authors.columns.contains("firstName"))
        #expect(authors.rows.first?[born] == .date(Date(timeIntervalSinceReferenceDate: -1_000_000_000)))

        let items = preview.samples[1]
        #expect(items.table.rowCount == .exact(2))
        #expect(items.columns.contains("Book.edition") && items.columns.contains("Magazine.edition"))
        let entity = try #require(items.columns.firstIndex(of: "Z_ENT"))
        #expect(Set(items.rows.map { $0[entity] }) == [.entity("Book"), .entity("Magazine")])

        let html = preview.html(timeZone: try #require(TimeZone(identifier: "UTC")))
        #expect(html.contains("Core Data store, 6 entities · "))
        #expect(html.contains("<h2>Author <span class=\"sub\">ZAUTHOR</span></h2>"))
        #expect(html.contains("<td>1969-04-24 22:13:20</td>"))
    }

    @Test func walDatabaseWithoutSidecarsIsReadImmutable() async throws {
        let preview = try await DatabasePreview.read(Corpus.url("wal-checkpointed.sqlite"))
        #expect(preview.ignoresWAL)
        #expect(preview.tables.map(\.name) == ["items"])
        #expect(preview.samples.first?.rows.count == 3)
        #expect(preview.html().contains("Recent changes may be missing"))
    }

    @Test func limitsBoundTheTablesAndColumnsShown() async throws {
        let fixture = try Fixture { db in
            let columns = (1...30).map { "c\($0)" }.joined(separator: ", ")
            for name in ["a", "b", "c"] {
                try db.execute(sql: "CREATE TABLE \(name)(\(columns)); INSERT INTO \(name)(c1) VALUES (1)")
            }
        }
        defer { fixture.remove() }

        let preview = try await DatabasePreview.read(fixture.url, limits: .init(tables: 2, sampledTables: 1, columns: 3))
        #expect(preview.tables.map(\.name) == ["a", "b"] && preview.omittedTables == 1 && preview.tableCount == 3)
        let sample = try #require(preview.samples.only)
        #expect(sample.columns == ["c1", "c2", "c3"] && sample.omittedColumns == 27)
        #expect(sample.rows == [[.integer(1), .null, .null]])

        let html = preview.html()
        #expect(html.contains(" · 3 tables"))
        #expect(html.contains("1 more not shown."))
        #expect(html.contains("Showing 3 of 30 columns."))
    }
}

extension Collection {
    fileprivate var only: Element? { count == 1 ? first : nil }
}
