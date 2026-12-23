#if os(macOS)
import AppKit
import SQLiteCore
import TabletMCP

/// The database windows the MCP tools can see, and what they do in them.
///
/// Each document window registers its session once it's in a window; a session leaves when it
/// closes or is freed.
final class MCPRegistry {
    static let shared = MCPRegistry()

    private struct Entry {
        weak var session: DatabaseSession?
        weak var window: NSWindow?
    }

    private var entries: [ObjectIdentifier: Entry] = [:]

    func register(_ session: DatabaseSession, window: NSWindow) {
        entries[ObjectIdentifier(session)] = Entry(session: session, window: window)
    }

    func unregister(_ session: DatabaseSession) {
        entries[ObjectIdentifier(session)] = nil
    }

    func window(showing session: DatabaseSession) -> NSWindow? {
        entries[ObjectIdentifier(session)]?.window
    }

    /// Open sessions, the frontmost window's first. Windows that aren't on screen, such as
    /// background tabs, come last.
    private var ordered: [(session: DatabaseSession, window: NSWindow?)] {
        entries = entries.filter { $0.value.session != nil }
        let order = Dictionary(NSApp.orderedWindows.enumerated().map { (ObjectIdentifier($1), $0) }, uniquingKeysWith: min)
        return entries.values
            .compactMap { entry in entry.session.map { (session: $0, window: entry.window) } }
            .sorted { a, b in
                let x = a.window.flatMap { order[ObjectIdentifier($0)] } ?? .max
                let y = b.window.flatMap { order[ObjectIdentifier($0)] } ?? .max
                return x != y ? x < y : a.session.database.url.path < b.session.database.url.path
            }
    }

    func openDatabases() -> [OpenDatabase] {
        ordered.enumerated().map { index, entry in
            OpenDatabase(url: entry.session.database.url, database: entry.session.database, isFrontmost: index == 0)
        }
    }

    func selection() -> SelectionSnapshot? {
        guard let session = ordered.first?.session, let grid = session.grid else { return nil }
        let source: SelectionSnapshot.Source =
            if let query = session.activeQuery {
                .query(name: query.name, sql: query.result?.prepared.statement ?? query.sql)
            } else {
                .table(grid.description.ref.name)
            }
        let selected = Array(grid.selectedRows.prefix(50))
        return SelectionSnapshot(
            database: OpenDatabase(url: session.database.url, database: session.database, isFrontmost: true),
            source: source,
            query: grid.query,
            filters: grid.spec.filters.map(\.displayText),
            rowCount: grid.rowCount,
            focus: grid.focus.flatMap { focus in
                grid.columns.indices.contains(focus.column)
                    ? SelectionSnapshot.Focus(row: focus.row, column: grid.columns[focus.column].name) : nil
            },
            selectedRowCount: grid.selectedRows.count,
            selectedRows: selected,
            locators: selected.map { grid.copyLocator(forRow: $0) }
        )
    }

    func show(_ request: ShowRequest, in database: OpenDatabase) throws -> String {
        guard let entry = ordered.first(where: { $0.session.database === database.database }) else {
            throw TabletMCPError("“\(database.name)” is no longer open.")
        }
        let session = entry.session
        session.showsCommandPalette = false
        let message: String
        switch request.content {
        case .table(let name, let filter):
            guard let summary = session.summary(named: name) else { throw TabletMCPError("“\(name)” is no longer in \(database.name).") }
            session.detailMode = .data
            session.show(summary.id) { description in
                let columns = description.browsableColumns.map(\.name)
                let filters = filter.map { [Filter(parsing: $0, columns: columns) ?? .anyColumn(contains: $0)] } ?? []
                return (QuerySpec(table: description.ref, filters: filters), nil)
            }
            message =
                if let filter { "Showing \(summary.name) in \(database.name), filtered by “\(filter)”." } else {
                    "Showing \(summary.name) in \(database.name)."
                }
        case .query(let sql):
            let query = session.newQuery(sql: sql)
            session.runQuery()
            message = "Opened \(query.name) in \(database.name) and ran it."
        }
        if let window = entry.window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        return message
    }
}

/// ``MCPRegistry`` for the MCP tools, which call it from the server's tasks.
nonisolated struct AppMCPHost: TabletMCPHost {
    func openDatabases() async -> [OpenDatabase] {
        await MCPRegistry.shared.openDatabases()
    }

    func selection() async -> SelectionSnapshot? {
        await MCPRegistry.shared.selection()
    }

    func show(_ request: ShowRequest, in database: OpenDatabase) async throws -> String {
        try await MCPRegistry.shared.show(request, in: database)
    }
}
#endif
