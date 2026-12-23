import Foundation
import GRDB
import MCP
import SQLiteCore
import Synchronization
import Testing

@testable import TabletMCP

/// The server end to end: real requests over the loopback interface, from the SDK's client in
/// both protocol eras and from plain HTTP.
@Suite(.serialized)
final class TabletMCPServiceTests {
    let directory: URL
    let url: URL
    let host: FakeHost
    let token = TabletMCPService.makeToken()

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "TabletMCPTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appending(path: "music.sqlite")
        let writer = try DatabaseQueue(path: url.path)
        try writer.write { db in
            try db.execute(
                sql: """
                    CREATE TABLE artists(id INTEGER PRIMARY KEY, name TEXT NOT NULL);
                    CREATE TABLE albums(
                        id INTEGER PRIMARY KEY,
                        artist_id INTEGER REFERENCES artists(id) ON DELETE CASCADE,
                        title TEXT,
                        notes TEXT,
                        cover BLOB
                    );
                    CREATE INDEX albums_artist ON albums(artist_id);
                    CREATE VIEW album_titles AS SELECT title FROM albums;
                    INSERT INTO artists VALUES (1, 'Ada'), (2, 'Grace');
                    """)
            try db.execute(
                sql: "INSERT INTO albums VALUES (1, 1, 'First', ?, x'00ff'), (2, 2, 'Second', NULL, zeroblob(2000))",
                arguments: [String(repeating: "n", count: 5_000)]
            )
        }
        try writer.close()
        host = FakeHost(databases: [OpenDatabase(url: url, database: try SQLiteDatabase(url: url), isFrontmost: true)])
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func withService(
        timeout: Duration = .seconds(30), _ body: (TabletMCPService) async throws -> Void
    ) async throws {
        let service = try await TabletMCPService.start(host: host, port: 0, token: token, version: "1.0", timeout: timeout)
        do {
            try await body(service)
        } catch {
            await service.stop()
            throw error
        }
        await service.stop()
    }

    private func connect(_ service: TabletMCPService, configuration: Client.Configuration = .default) async throws -> Client {
        let token = token
        let transport = HTTPClientTransport(
            endpoint: service.endpoint,
            opensStandaloneStream: false,
            requestModifier: { request in request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        )
        let client = Client(name: "TabletMCPTests", version: "1.0", configuration: configuration)
        _ = try await client.connect(transport: transport)
        return client
    }

    private func object(_ result: CallTool.Result) throws -> [String: Value] {
        #expect(!result.isError)
        return try #require(result.structuredContent?.objectValue)
    }

    private func text(_ result: CallTool.Result) -> String {
        result.content.compactMap { if case .text(let text, _, _) = $0 { text } else { nil } }.joined()
    }

    @Test func statelessClientListsAndCallsTools() async throws {
        try await withService { service in
            let client = try await connect(service)
            #expect(await client.connectionInfo?.isStateless == true)
            let tools = try await client.listTools().tools
            #expect(
                Set(tools.map(\.name))
                    == ["list_databases", "list_tables", "describe_table", "run_query", "get_selection", "show_in_tablet"])
            #expect(tools.filter { $0.annotations.readOnlyHint == true }.count == 5)

            let databases = try object(try await client.callTool(name: "list_databases"))
            let first = try #require(databases["databases"]?.arrayValue?.first?.objectValue)
            #expect(first["name"] == "music.sqlite")
            #expect(first["tables"] == 2)
            #expect(first["views"] == 1)
            await client.disconnect()
        }
    }

    @Test func handshakeClientCallsTools() async throws {
        try await withService { service in
            let client = try await connect(service, configuration: .handshake)
            #expect(await client.connectionInfo?.isStateless == false)
            let tables = try object(try await client.callTool(name: "list_tables", arguments: ["database": "music"]))
            let names = tables["tables"]?.arrayValue?.compactMap { $0.objectValue?["name"]?.stringValue }
            #expect(names == ["albums", "artists", "album_titles"])
            #expect(tables["tables"]?.arrayValue?.first?.objectValue?["rows"] == 2)
            await client.disconnect()
        }
    }

    @Test func describesColumnsKeysAndIndexes() async throws {
        try await withService { service in
            let client = try await connect(service)
            let table = try object(try await client.callTool(name: "describe_table", arguments: ["table": "ALBUMS"]))
            #expect(table["name"] == "albums")
            #expect(table["columns"]?.arrayValue?.count == 5)
            #expect(table["columns"]?.arrayValue?.first == ["name": "id", "type": "INTEGER", "primary_key_position": 1])
            let key = try #require(table["foreign_keys"]?.arrayValue?.first?.objectValue)
            #expect(key["references_table"] == "artists")
            #expect(key["columns"] == ["artist_id"])
            #expect(key["on_delete"] == "CASCADE")
            #expect(table["indexes"]?.arrayValue?.first?.objectValue?["name"] == "albums_artist")
            let artists = try object(try await client.callTool(name: "describe_table", arguments: ["table": "artists"]))
            #expect(artists["referenced_by"] == [["table": "albums", "columns": ["artist_id"], "references_columns": ["id"]]])

            let missing = try await client.callTool(name: "describe_table", arguments: ["table": "songs"])
            #expect(missing.isError)
            #expect(text(missing).contains("albums, artists"))
            await client.disconnect()
        }
    }

    @Test func runQueryReturnsRowsAndCapsLongValues() async throws {
        try await withService { service in
            let client = try await connect(service)
            let result = try object(
                try await client.callTool(
                    name: "run_query", arguments: ["sql": "SELECT id, notes, cover FROM albums ORDER BY id;", "limit": 1]))
            #expect(result["columns"] == [["name": "id", "type": "INTEGER"], ["name": "notes", "type": "TEXT"], ["name": "cover", "type": "BLOB"]])
            #expect(result["row_count"] == 1)
            #expect(result["truncated"] == true)
            let row = try #require(result["rows"]?.arrayValue?.first?.arrayValue)
            #expect(row[0] == 1)
            #expect(row[1].objectValue?["length"] == 5_000)
            #expect(row[1].objectValue?["text"]?.stringValue?.count == CellJSON.maxTextLength)
            #expect(row[2] == ["blob_bytes": 2, "base64": "AP8="])

            let big = try object(try await client.callTool(name: "run_query", arguments: ["sql": "SELECT cover FROM albums WHERE id = 2"]))
            #expect(big["rows"] == [[["blob_bytes": 2000]]])
            #expect(big["truncated"] == false)
            await client.disconnect()
        }
    }

    @Test func runQueryRefusesWritesAndBadSQL() async throws {
        try await withService { service in
            let client = try await connect(service)
            let delete = try await client.callTool(name: "run_query", arguments: ["sql": "DELETE FROM albums"])
            #expect(delete.isError)
            #expect(text(delete).contains("DELETE"))
            let two = try await client.callTool(name: "run_query", arguments: ["sql": "SELECT 1; SELECT 2"])
            #expect(two.isError)
            let typo = try await client.callTool(name: "run_query", arguments: ["sql": "SELECT nope FROM albums"])
            #expect(typo.isError)
            #expect(text(typo).contains("nope"))
            let missing = try await client.callTool(name: "run_query", arguments: [:])
            #expect(missing.isError)
            await client.disconnect()
        }
        let count = try await SQLiteDatabase(url: url).describeQuery("SELECT count(*) FROM albums", name: "q")
        #expect(count.description.columns.count == 1)
    }

    @Test func runQueryStopsAfterTheTimeout() async throws {
        try await withService(timeout: .milliseconds(300)) { service in
            let client = try await connect(service)
            let start = ContinuousClock.now
            let endless = try await client.callTool(
                name: "run_query",
                arguments: ["sql": "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c) SELECT count(*) FROM c"]
            )
            #expect(endless.isError)
            #expect(text(endless).contains("0.3 seconds"))
            #expect(ContinuousClock.now - start < .seconds(5))
            await client.disconnect()
        }
    }

    @Test func getSelectionReadsTheSelectedRows() async throws {
        let open = host.databases[0]
        let table = try await open.database.table("albums")
        var query = BrowseQuery(table, sort: SortSpec(column: "title", ascending: false))
        query.columns = ["id", "title"]
        host.selectionValue.withLock {
            $0 = SelectionSnapshot(
                database: open, source: .table("albums"), query: query, filters: ["title contains “s”"],
                rowCount: .exact(2), focus: .init(row: 0, column: "title"), selectedRowCount: 2, selectedRows: [0, 1],
                locators: [.key([2.databaseValue]), .key([1.databaseValue])]
            )
        }
        try await withService { service in
            let client = try await connect(service)
            let selection = try object(try await client.callTool(name: "get_selection"))
            #expect(selection["table"] == "albums")
            #expect(selection["sort"] == [["column": "title", "ascending": false]])
            #expect(selection["filters"] == ["title contains “s”"])
            #expect(selection["rows"] == 2)
            #expect(selection["focused_cell"] == ["row": 1, "column": "title", "value": "Second"])
            #expect(selection["selected_row_count"] == 2)
            #expect(
                selection["selected_rows"] == [
                    ["row": 1, "values": ["id": 2, "title": "Second"]],
                    ["row": 2, "values": ["id": 1, "title": "First"]],
                ])
            await client.disconnect()
        }
    }

    @Test func showInTabletChecksWhatItShows() async throws {
        try await withService { service in
            let client = try await connect(service)
            let shown = try await client.callTool(
                name: "show_in_tablet", arguments: ["table": "ARTISTS", "filter": "name = Ada"])
            #expect(!shown.isError)
            #expect(text(shown) == "Showed artists")
            let query = try await client.callTool(name: "show_in_tablet", arguments: ["sql": "SELECT * FROM artists"])
            #expect(!query.isError)
            for arguments: [String: Value] in [
                [:], ["table": "artists", "sql": "SELECT 1"], ["sql": "DROP TABLE artists"], ["table": "nope"],
                ["sql": "SELECT 1", "filter": "x"],
            ] {
                let refused = try await client.callTool(name: "show_in_tablet", arguments: arguments)
                #expect(refused.isError, "\(arguments)")
            }
            await client.disconnect()
        }
        #expect(
            host.shown.withLock { $0 } == [
                ShowRequest(.table("artists", filter: "name = Ada")), ShowRequest(.query("SELECT * FROM artists")),
            ])
    }

    @Test func refusesRequestsWithoutTheTokenOrFromWebPages() async throws {
        try await withService { service in
            let discover =
                #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"curl","version":"1"}}}"#
            func post(path: String = TabletMCPService.path, method: String = "POST", headers: [String: String]) async throws -> Int {
                var request = URLRequest(url: URL(string: "http://127.0.0.1:\(service.port)\(path)")!)
                request.httpMethod = method
                if method == "POST" { request.httpBody = Data(discover.utf8) }
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
                for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
                let (_, response) = try await URLSession.shared.data(for: request)
                return (response as? HTTPURLResponse)?.statusCode ?? 0
            }
            let auth = "Bearer \(token)"
            let cases: [(path: String, method: String, headers: [String: String], status: Int)] = [
                (TabletMCPService.path, "POST", ["Authorization": auth], 200),
                (TabletMCPService.path, "POST", [:], 401),
                (TabletMCPService.path, "POST", ["Authorization": "Bearer wrong"], 401),
                (TabletMCPService.path, "POST", ["Authorization": auth, "Origin": "https://example.com"], 403),
                (TabletMCPService.path, "POST", ["Authorization": auth, "Origin": "http://localhost:\(service.port)"], 200),
                ("/other", "POST", ["Authorization": auth], 404),
                (TabletMCPService.path, "GET", ["Authorization": auth], 405),
            ]
            for test in cases {
                let status = try await post(path: test.path, method: test.method, headers: test.headers)
                #expect(status == test.status, "\(test.method) \(test.path) \(test.headers)")
            }
        }
    }

    @Test func stoppingFreesThePort() async throws {
        let first = try await TabletMCPService.start(host: host, port: 0, token: token, version: "1.0")
        let port = first.port
        await #expect(throws: (any Error).self) {
            _ = try await TabletMCPService.start(host: self.host, port: port, token: self.token, version: "1.0")
        }
        await first.stop()
        let second = try await TabletMCPService.start(host: host, port: port, token: token, version: "1.0")
        #expect(second.port == port)
        await second.stop()
    }

    @Test func resolvesDatabasesByPathNameOrStem() throws {
        let database = host.databases[0].database
        let databases = [
            OpenDatabase(url: URL(fileURLWithPath: "/a/one.sqlite"), database: database, isFrontmost: false),
            OpenDatabase(url: URL(fileURLWithPath: "/b/two.db"), database: database, isFrontmost: true),
            OpenDatabase(url: URL(fileURLWithPath: "/c/two.sqlite"), database: database, isFrontmost: false),
        ]
        #expect(try TabletTools.resolve(nil, in: databases).url.path == "/b/two.db")
        #expect(try TabletTools.resolve("ONE", in: databases).url.path == "/a/one.sqlite")
        #expect(try TabletTools.resolve("two.sqlite", in: databases).url.path == "/c/two.sqlite")
        #expect(try TabletTools.resolve("/a/../b/two.db", in: databases).url.path == "/b/two.db")
        #expect(throws: TabletMCPError.self) { try TabletTools.resolve("two", in: databases) }
        #expect(throws: TabletMCPError.self) { try TabletTools.resolve("three", in: databases) }
        #expect(throws: TabletMCPError.self) { try TabletTools.resolve(nil, in: []) }
    }
}

final class FakeHost: TabletMCPHost {
    let databases: [OpenDatabase]
    let selectionValue = Mutex<SelectionSnapshot?>(nil)
    let shown = Mutex<[ShowRequest]>([])

    init(databases: [OpenDatabase]) {
        self.databases = databases
    }

    func openDatabases() async -> [OpenDatabase] { databases }

    func selection() async -> SelectionSnapshot? { selectionValue.withLock { $0 } }

    func show(_ request: ShowRequest, in database: OpenDatabase) async throws -> String {
        shown.withLock { $0.append(request) }
        if case .table(let name, _) = request.content { return "Showed \(name)" }
        return "Ran the query"
    }
}

extension SQLiteDatabase {
    func table(_ name: String) async throws -> TableDescription {
        let summary = try #require(try await schema().all.first { $0.name == name })
        return try await describe(summary)
    }
}
