import CryptoKit
import Foundation
import GRDB
import Testing

@testable import SQLiteCore

/// Behavior on the odd-case databases from `Scripts/generate-corpus.sh`. What the hand-built
/// fixtures in the other suites already cover (paging order, quoting, previews, open modes) isn't
/// repeated here.
@Suite struct CorpusTests {
    // MARK: Whole corpus

    /// Opens every corpus database the way the app does (read-only, falling back to immutable for
    /// WAL databases), then browses every relation it lists, system tables included. The only
    /// failures must be the deliberate ones, each reported as a `SQLiteCoreError`, and no database
    /// or `-wal` file may change.
    @Test func everyRelationBrowsesOrFailsCleanlyAndNoFileChanges() async throws {
        let directory = try Corpus.copy()
        defer { try? FileManager.default.removeItem(at: directory) }
        let before = try snapshot(directory)

        var openFailures: [String: SQLiteCoreError] = [:]
        var openedImmutable: [String] = []
        var relationFailures: [String: SQLiteCoreError] = [:]
        for name in before.keys.filter({ $0.hasSuffix(".sqlite") }).sorted() {
            let url = directory.appending(path: name)
            let database: SQLiteDatabase
            let schema: DatabaseSchema
            do {
                (database, schema) = try await openLikeTheApp(url)
            } catch let error as SQLiteCoreError {
                openFailures[name] = error
                continue
            }
            if database.mode == .immutable {
                openedImmutable.append(name)
            }
            for summary in schema.all {
                let label = "\(name)/\(summary.name)"
                do {
                    let table = try await database.describe(summary)
                    let rows = try await database.browseAll(BrowseQuery(table), pageSize: 7)
                    #expect(rows.count == (try await database.exactRowCount(table.ref)), "\(label)")
                } catch let error as SQLiteCoreError {
                    relationFailures[label] = error
                }
            }
        }

        // SQLite would treat a zero-length file as an empty database, but there's nothing to browse
        // and it's far more often a failed copy, so the header check rejects it.
        #expect(openFailures == ["zero-bytes.sqlite": .notADatabase])
        #expect(openedImmutable == ["wal-checkpointed.sqlite"])
        #expect(
            relationFailures.keys.sorted() == [
                "corrupt.sqlite/damaged",
                "views.sqlite/broken",
                "virtual-tables.sqlite/embeddings",
            ])
        #expect(try snapshot(directory) == before)
    }

    private func openLikeTheApp(_ url: URL) async throws -> (SQLiteDatabase, DatabaseSchema) {
        do {
            let database = try SQLiteDatabase(url: url, mode: .readOnly)
            return (database, try await database.schema())
        } catch let error as SQLiteCoreError where (try? DatabaseFileHeader(contentsOf: url))?.isWAL == true {
            guard case .cannotOpen = error else { throw error }
            let database = try SQLiteDatabase(url: url, mode: .immutable)
            return (database, try await database.schema())
        }
    }

    /// SHA-256 of every file in `directory`. `-shm` files are left out: they hold SQLite's
    /// shared-memory WAL index, which readers may create or rewrite, and never data.
    private func snapshot(_ directory: URL) throws -> [String: String] {
        var digests: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
        where !name.hasSuffix("-shm") {
            let data = try Data(contentsOf: directory.appending(path: name))
            digests[name] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        return digests
    }

    // MARK: WAL

    @Test func tablesCreatedOnlyInTheLogNeedReadOnlyMode() async throws {
        let readOnly = try Corpus.open("wal.sqlite")
        let immutable = try Corpus.open("wal.sqlite", mode: .immutable)
        #expect(try await readOnly.schema().tables.map(\.name) == ["items", "late"])
        #expect(try await immutable.schema().tables.map(\.name) == ["items"])
    }

    @Test func walDatabaseWithoutSidecarsOpensOnlyImmutable() async throws {
        let error = await #expect(throws: SQLiteCoreError.self) {
            _ = try await Corpus.open("wal-checkpointed.sqlite").schema()
        }
        guard case .cannotOpen? = error else {
            Issue.record("expected cannotOpen, got \(String(describing: error))")
            return
        }
        let immutable = try Corpus.open("wal-checkpointed.sqlite", mode: .immutable)
        #expect(try await immutable.exactRowCount(TableRef(name: "items")) == 3)
    }

    // MARK: Table kinds

    @Test func strictTablesKeepDeclaredAndAnyStorageClasses() async throws {
        let database = try Corpus.open("strict.sqlite")
        let schema = try await database.schema()
        let readings = try #require(schema.tables.first { $0.name == "readings" })
        let tags = try #require(schema.tables.first { $0.name == "tags" })
        #expect(readings.isStrict && !readings.isWithoutRowID)
        #expect(tags.isStrict && tags.isWithoutRowID)
        #expect(try await database.describe(tags).rowKey == .primaryKey(["name"]))

        let table = try await database.describe(readings)
        #expect(table.columns.map(\.presentation) == [.integer, .text, .real, .blob, .any])
        let rows = try await database.browseAll(BrowseQuery(table), pageSize: 2)
        // A STRICT REAL column stores the integers 2 and 0 as REAL; ANY keeps what was stored.
        #expect(rows.map { $0[2].storageClass } == [.real, .real, .null, .real, .real])
        #expect(rows.map { $0[4].storageClass } == [.integer, .text, .real, .blob, .null])
        #expect(rows[1][4].value == "42".databaseValue)
    }

    @Test func withoutRowIDKeysetFollowsKeyCollationAndDirection() async throws {
        let database = try Corpus.open("without-rowid.sqlite")
        let settings = try await database.table("settings")
        #expect(settings.rowKey == .primaryKey(["key"]))
        let keys = try await database.browseAll(BrowseQuery(settings), pageSize: 3).map { $0[0].value }
        #expect(keys == (try await database.expected("SELECT key FROM settings ORDER BY key")))
        // NOCASE order: BINARY would put every capitalized key first and end with "iota".
        #expect(keys.last == "Zeta".databaseValue)

        // The key's b-tree is (day ASC, seq DESC); browsing still follows ascending key order.
        let log = try await database.table("log")
        #expect(log.rowKey == .primaryKey(["day", "seq"]))
        let notes = try await database.browseAll(BrowseQuery(log), pageSize: 7).map { $0[2].value }
        #expect(notes == (try await database.expected("SELECT note FROM log ORDER BY day, seq")))
    }

    @Test func viewColumnsKeepTheNamesSQLiteGivesThem() async throws {
        let database = try Corpus.open("views.sqlite")
        let view = try await database.table("duplicate_names")
        #expect(view.columns.map(\.name) == ["a", "a:1", "b * 2"])
        let rows = try await database.browseAll(BrowseQuery(view), pageSize: 10)
        #expect(rows.count == 25)
        #expect(rows[3].map(\.value) == ["row 4".databaseValue, "row 4".databaseValue, 80.databaseValue])

        // A view over a dropped table is still listed; describing it reports SQLite's reason.
        let broken = try #require(try await database.schema().views.first { $0.name == "broken" })
        let error = await #expect(throws: SQLiteCoreError.self) { try await database.describe(broken) }
        #expect(error == .sqlite(code: 1, message: "no such table: main.gone"))
    }

    @Test(.enabled(if: Corpus.includes(module: "fts5"), "the sqlite3 tool that generated the corpus has no FTS5"))
    func fts5TablesHideHiddenColumnsAndShadowTables() async throws {
        let database = try Corpus.open("virtual-tables.sqlite")
        let schema = try await database.schema()
        let summary = try #require(schema.tables.first { $0.name == "docs" })
        #expect(summary.kind == .virtual)
        let shadowTables = schema.system.filter { $0.kind == .shadow && $0.name.hasPrefix("docs_") }.map(\.name)
        #expect(shadowTables.sorted() == ["docs_config", "docs_content", "docs_data", "docs_docsize", "docs_idx"])

        let docs = try await database.describe(summary)
        #expect(docs.columns.filter { $0.hidden == 1 }.map(\.name) == ["docs", "rank"])
        let query = BrowseQuery(docs)
        #expect(query.columns == ["title", "body"])
        #expect(try await database.browseAll(query, pageSize: 6).count == 20)

        let structure = try await database.structure(of: summary)
        #expect(structure.module == "fts5")
        #expect(structure.table?.columns.map(\.name).prefix(2) == ["title", "body"])
        #expect(structure.unavailable == nil)
    }

    @Test(.enabled(if: Corpus.includes(module: "rtree"), "the sqlite3 tool that generated the corpus has no R*Tree"))
    func rtreeTablesBrowseAndHideShadowTables() async throws {
        let database = try Corpus.open("virtual-tables.sqlite")
        let schema = try await database.schema()
        #expect(schema.tables.first { $0.name == "places" }?.kind == .virtual)
        let shadowTables = schema.system.filter { $0.kind == .shadow && $0.name.hasPrefix("places_") }.map(\.name)
        #expect(shadowTables.sorted() == ["places_node", "places_parent", "places_rowid"])
        #expect(try await database.exactRowCount(TableRef(name: "places")) == 10)
        let places = try await database.table("places")
        #expect(try await database.browseAll(BrowseQuery(places), pageSize: 4).count == 10)
    }

    @Test func tablesWithAMissingModuleFailAlone() async throws {
        let database = try Corpus.open("virtual-tables.sqlite")
        let schema = try await database.schema()
        let embeddings = try #require(schema.tables.first { $0.name == "embeddings" })
        #expect(embeddings.kind == .virtual)

        // The sqlite-vec table can't be described without its extension, which Tablet can't load
        // (see docs/decisions/0001-sqlite-library.md). Nothing else on the connection is affected.
        let error = await #expect(throws: SQLiteCoreError.self) { try await database.describe(embeddings) }
        #expect(error == .missingModule("vec0"))
        #expect(try await database.schema().tables.contains { $0.name == "embeddings" })
        #expect(try await database.info().pageSize > 0)

        // Its definition is still shown on the Structure tab, with the reason it can't be browsed.
        let structure = try await database.structure(of: embeddings)
        #expect(structure.module == "vec0")
        #expect(structure.sql?.contains("vec0") == true)
        #expect(structure.table == nil)
        #expect(structure.unavailable == .missingModule("vec0"))
    }

    @Test func generatedColumnsAreBrowsedAndSortable() async throws {
        let database = try Corpus.open("generated-columns.sqlite")
        let people = try await database.table("people")
        #expect(people.columns.map(\.hidden) == [0, 0, 0, 2, 3, 0, 2])
        #expect(people.columns.filter(\.isGenerated).map(\.name) == ["full_name", "initials", "age"])
        #expect(people.isIndexedLeading("age"))

        let query = BrowseQuery(people, sort: SortSpec(column: "age"))
        #expect(query.columns == people.columns.map(\.name))
        let rows = try await database.browseAll(query, pageSize: 4)
        #expect(rows.map { $0[3].value } == (try await database.expected("SELECT full_name FROM people ORDER BY age, rowid")))
        #expect(rows.map { $0[4].value } == (try await database.expected("SELECT initials FROM people ORDER BY age, rowid")))
    }

    @Test func foreignKeysAreDescribedIncludingImplicitAndCompositeKeys() async throws {
        let database = try Corpus.open("foreign-keys.sqlite")
        let books = try await database.table("books")
        let keys = books.foreignKeys.map { key in
            [
                key.destinationTable,
                key.originColumns.joined(separator: ","),
                key.destinationColumns.map { $0 ?? "<primary key>" }.joined(separator: ","),
                key.onUpdate,
                key.onDelete,
            ]
        }
        #expect(
            keys == [
                ["editions", "isbn,printing", "isbn,printing", "NO ACTION", "NO ACTION"],
                ["books", "sequel_of", "id", "CASCADE", "SET NULL"],
                ["authors", "author_id", "<primary key>", "NO ACTION", "CASCADE"],
            ])
    }

    /// Following each of a book's keys finds the row it refers to: through the primary key when
    /// the key names no columns, across both columns of a composite key, within the same table,
    /// nothing for a NULL, and no row for the orphan.
    @Test func foreignKeysFindTheRowsTheyReferTo() async throws {
        let database = try Corpus.open("foreign-keys.sqlite")
        let books = try await database.table("books")
        let rows = try await database.fetchPage(BrowseQuery(books, spec: QuerySpec(table: books.ref)), start: .first, limit: 10).rows
        let columns = books.columns.map(\.name)
        func follow(book: Int, to table: String) async throws -> [String]? {
            let key = try #require(books.foreignKeys.first { $0.destinationTable == table })
            let values = key.originColumns.map { rows[book - 1][columns.firstIndex(of: $0)!].value }
            let destination = try await database.table(table)
            guard let filters = key.filters(matching: values, in: destination) else { return nil }
            let query = try BrowseQuery(destination, spec: QuerySpec(table: destination.ref, filters: filters))
            return try await database.fetchPage(query, start: .first, limit: 10).rows.map { row in
                row.map(\.value.description).joined(separator: ",")
            }
        }
        #expect(try await follow(book: 1, to: "authors") == ["1,\"Ursula K. Le Guin\""])
        #expect(try await follow(book: 1, to: "editions") == ["\"978-0441478125\",2"])
        #expect(try await follow(book: 3, to: "books") == ["2,\"Parable of the Sower\",2,\"978-0446675505\",1,NULL"])
        #expect(try await follow(book: 3, to: "editions") == nil)  // isbn and printing are NULL
        #expect(try await follow(book: 4, to: "authors") == [])  // author 999 doesn't exist
    }

    // MARK: Values

    @Test func textAndBlobEdgeCasesKeepTheirStorageClass() async throws {
        let database = try Corpus.open("text-and-blobs.sqlite")
        let query = BrowseQuery(try await database.table("samples"))
        let cells = try await database.browseAll(query, pageSize: 4).map { $0[2] }
        #expect(cells.map(\.storageClass) == [.text, .text, .text, .blob, .null, .blob, .blob, .text, .text])

        // Invalid UTF-8 decodes with replacement characters instead of failing the page.
        #expect(cells[0].value == "Héllo\u{FFFD}\u{FFFD}".databaseValue)
        #expect(!cells[0].isTruncated)
        // SQLite's text functions stop at an embedded NUL, so the preview ends there and isn't
        // marked as truncated. The full value is still reachable.
        #expect(cells[1].value == "a".databaseValue)
        #expect(cells[1].length == 1 && !cells[1].isTruncated)
        let full = try await database.fetchCell(query, column: "value", at: .key([2.databaseValue]))
        #expect(full?.value == "a\u{0}b".databaseValue)
        // An empty BLOB isn't confused with a large BLOB that was left out.
        #expect(cells[3].value == Data().databaseValue && cells[3].length == 0 && !cells[3].isTruncated)
        // BLOBs up to the inline limit are loaded; one byte more and only the size comes back.
        #expect(cells[5].length == 65_536 && !cells[5].isTruncated)
        #expect(cells[6].length == 65_537 && cells[6].isTruncated && cells[6].value == Data().databaseValue)
        // Lengths count Unicode scalars, as SQLite does: e, combining acute, space, woman, ZWJ, laptop.
        #expect(cells[7].length == 6 && !cells[7].isTruncated)
        // Previews still truncate when the text starts with an invalid byte.
        #expect(cells[8].length == 601 && cells[8].isTruncated)
    }

    @Test func utf16DatabasesDecodeAndPreviewByCharacter() async throws {
        let database = try Corpus.open("utf16.sqlite")
        #expect(database.header.textEncoding == .utf16le)
        #expect(try await database.info().encoding == "UTF-16le")
        let cells = try await database.browseAll(BrowseQuery(try await database.table("words")), pageSize: 3).map { $0[1] }
        #expect(cells[0..<3].map(\.value) == ["naïve", "日本語", "👍 astral"].map(\.databaseValue))
        #expect(cells[2].length == 8 && !cells[2].isTruncated)
        #expect(cells[3].length == 600 && cells[3].isTruncated)
        #expect(cells[3].value == String(repeating: "é", count: 512).databaseValue)
    }

    // MARK: Application schemas and damaged files

    @Test func coreDataStoresBrowseLikeAnyOtherSchema() async throws {
        let database = try Corpus.open("core-data.sqlite")
        let schema = try await database.schema()
        #expect(
            schema.tables.map(\.name) == [
                "Z_2TAGS", "Z_METADATA", "Z_MODELCACHE", "Z_PRIMARYKEY", "ZCOMPANY", "ZPERSON", "ZTAG",
            ])

        let person = try await database.table("ZPERSON")
        #expect(person.rowKey == .rowid("rowid"))
        #expect(person.rowIDAliasColumn == "Z_PK")
        #expect(person.isIndexedLeading("ZCOMPANY"))
        // Core Data declares dates as TIMESTAMP and binds seconds since 2001-01-01 as REAL.
        let birthdate = try #require(person.columns.firstIndex { $0.name == "ZBIRTHDATE" })
        #expect(person.columns[birthdate].presentation == .date)

        let query = BrowseQuery(person, sort: SortSpec(column: "ZCOMPANY", ascending: false))
        let rows = try await database.browseAll(query, pageSize: 2)
        #expect(rows.map { $0[5].value } == (try await database.expected("SELECT ZNAME FROM ZPERSON ORDER BY ZCOMPANY DESC, rowid DESC")))
        // TIMESTAMP has NUMERIC affinity, which stores whole seconds as INTEGER: date cells must
        // accept both numeric storage classes.
        #expect(rows.map { $0[birthdate].storageClass } == [.integer, .integer, .integer, .real, .null])

        // The to-many join table has a composite primary key but is still a rowid table.
        let join = try await database.table("Z_2TAGS")
        #expect(join.rowKey == .rowid("rowid"))
        #expect(join.rowIDAliasColumn == nil)
        #expect(join.isIndexedLeading("Z_2PEOPLE") && join.isIndexedLeading("Z_3TAGS"))
    }

    @Test func emptyDatabasesHaveOnlyTheSchemaTable() async throws {
        let database = try Corpus.open("empty.sqlite")
        let schema = try await database.schema()
        #expect(schema.tables.isEmpty && schema.views.isEmpty)
        #expect(schema.system.map(\.name) == ["sqlite_schema"])
        #expect(try await database.info().pageCount == 1)
    }

    @Test func corruptionIsReportedForTheDamagedTableOnly() async throws {
        let database = try Corpus.open("corrupt.sqlite")
        #expect(try await database.schema().tables.map(\.name) == ["damaged", "intact"])
        let query = BrowseQuery(try await database.table("damaged"))

        // Rows before the damaged page still load, so the grid can show them.
        #expect(try await database.fetchPage(query, start: .first, limit: 256).rows.count == 256)

        let browseError = await #expect(throws: SQLiteCoreError.self) {
            _ = try await database.browseAll(query, pageSize: 256)
        }
        guard case .corrupt? = browseError else {
            Issue.record("expected corrupt, got \(String(describing: browseError))")
            return
        }
        // The background anchor scan reports the same error through its stream.
        let scanError = await #expect(throws: SQLiteCoreError.self) {
            for try await _ in database.scanAnchors(query, stride: 256) {}
        }
        #expect(scanError == browseError)
        #expect(try await database.exactRowCount(TableRef(name: "intact")) == 3)
    }
}
