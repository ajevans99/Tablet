import Foundation
import SQLiteCore

/// Queries: the sidebar's Queries section, running them, and remembering them per database.
extension DatabaseSession {
    /// What the sidebar has selected: a table or view, or a query.
    enum SidebarItem: Hashable {
        case table(TableSummary.ID)
        case query(QueryEditor.ID)
    }

    var activeQuery: QueryEditor? {
        guard let activeQueryID else { return nil }
        return queries.first { $0.id == activeQueryID }
    }

    var sidebarSelection: SidebarItem? {
        get { activeQueryID.map(SidebarItem.query) ?? selection.map(SidebarItem.table) }
        set {
            switch newValue {
            case .table(let id): showTable(id)
            case .query(let id): showQuery(id)
            case nil: break
            }
        }
    }

    /// The sidebar's selection. On iPhone, going back to the sidebar clears it, so that tapping the
    /// same item again is a change that opens it.
    subscript(sidebarSelectionIsCompact isCompact: Bool) -> SidebarItem? {
        get { isCompact && isSidebarSelectionCleared ? nil : sidebarSelection }
        set {
            isSidebarSelectionCleared = newValue == nil
            sidebarSelection = newValue
        }
    }

    /// Shows a table, leaving the query that was showing.
    func showTable(_ id: TableSummary.ID) {
        isSidebarSelectionCleared = false
        leaveQuery()
        if selection != id { selection = id }
    }

    func showQuery(_ id: QueryEditor.ID) {
        isSidebarSelectionCleared = false
        guard activeQueryID != id, let query = queries.first(where: { $0.id == id }) else { return }
        clearNotice()
        pauseShownQuery()
        activeQueryID = id
        query.result?.grid.resume()
        filterBar.attach(query.result?.grid)
        loadCompletionCatalog()
        diagnoseSoon(query)
    }

    /// Shows the selected table again, if a query was showing.
    func leaveQuery() {
        guard activeQueryID != nil else { return }
        pauseShownQuery()
        activeQueryID = nil
        tableGrid?.reloadIfNeeded()
        filterBar.attach(tableGrid)
    }

    /// Stops counting the rows of a query that's going out of sight; ``showQuery(_:)`` resumes it.
    private func pauseShownQuery() {
        activeQuery?.result?.grid.stop()
    }

    // MARK: Editing the list

    /// Adds a query and shows it, starting from `sql` or a `SELECT` of the selected table.
    @discardableResult
    func newQuery(sql: String? = nil) -> QueryEditor {
        let text = sql ?? selectedTableName.map { "SELECT * FROM \(SQLCompletionCatalog.identifier($0))\n" } ?? ""
        let query = QueryEditor(SavedQuery(id: UUID(), name: nextQueryName(), sql: text))
        query.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        // One made for a table or by another app already has its SQL.
        if sql == nil { query.assistant.panel = .request }
        observe(query)
        queries.append(query)
        detailMode = .data
        showQuery(query.id)
        query.requestFocus()
        saveQueriesSoon()
        return query
    }

    func duplicateQuery(_ id: QueryEditor.ID) {
        guard let original = queries.first(where: { $0.id == id }) else { return }
        let copy = QueryEditor(SavedQuery(id: UUID(), name: "\(original.name) copy", sql: original.sql))
        observe(copy)
        queries.insert(copy, at: (queries.firstIndex { $0.id == id } ?? queries.count - 1) + 1)
        showQuery(copy.id)
        saveQueriesSoon()
    }

    func deleteQuery(_ id: QueryEditor.ID) {
        guard let index = queries.firstIndex(where: { $0.id == id }) else { return }
        if activeQueryID == id { leaveQuery() }
        queries[index].close()
        queries.remove(at: index)
        saveQueriesSoon()
    }

    private func nextQueryName() -> String {
        let names = Set(queries.map(\.name))
        var number = 1
        while names.contains("Query \(number)") { number += 1 }
        return "Query \(number)"
    }

    private func observe(_ query: QueryEditor) {
        query.onChange = { [weak self, weak query] in
            self?.saveQueriesSoon()
            if let query { self?.diagnoseSoon(query) }
        }
    }

    // MARK: Running

    var isRunningQuery: Bool { activeQuery?.isRunning == true }

    /// Runs the shown query's selected text, or the statement around its cursor.
    func runQuery() {
        guard let query = activeQuery else { return }
        clearNotice()
        let statement = query.statementToRun()
        if !SQLScript.statements(in: statement).isEmpty {
            recordHistory(statement)
            Analytics.send(.queryRun)
        }
        run(statement, in: query, announcesEnd: true)
    }

    /// Runs `statement` and shows its rows as `query`'s result. `keeping` is a sort and filter to
    /// apply to the new rows, if they still fit, as when a result is read again. `announcesEnd`
    /// plays a haptic when a run the user asked for succeeds or fails.
    private func run(_ statement: String, in query: QueryEditor, keeping kept: QuerySpec? = nil, announcesEnd: Bool = false) {
        let database = self.database
        let name = query.name
        let sql = query.sql
        let started = ContinuousClock.now
        query.begin(
            Task { [weak self, weak query] in
                do {
                    let prepared = try await database.describeQuery(statement, name: name)
                    let table = try await PreparedTable.prepare(prepared.description, database: database)
                    try Task.checkCancellation()
                    guard let self, let query else { return }
                    // The document opened the file again while this ran: run it on the new connection.
                    guard database === self.database else {
                        return self.run(statement, in: query, keeping: kept, announcesEnd: announcesEnd)
                    }
                    let grid = GridModel(prepared: table, database: database, session: self)
                    query.finish(.init(grid: grid, prepared: prepared, elapsed: ContinuousClock.now - started))
                    if announcesEnd { Platform.play(.success) }
                    self.nameQuery(query, statement: statement)
                    guard self.activeQueryID == query.id else { return }
                    if var kept, kept != QuerySpec(table: kept.table) {
                        kept.table = table.description.ref
                        if (try? BrowseQuery(table.description, spec: kept)) != nil {
                            return self.apply((kept, nil), to: grid)
                        }
                    }
                    grid.start()
                    self.attachFilterBar(grid)
                } catch is CancellationError {
                } catch {
                    let diagnostics = await self?.diagnostics(for: sql)
                    guard !Task.isCancelled else { return }
                    query?.fail(error.localizedDescription, diagnostics: query?.sql == sql ? diagnostics : nil)
                    if announcesEnd { Platform.play(.error) }
                }
            })
    }

    /// Reads query results again after the database changed. The shown one updates in place, or
    /// runs again if its rows were a snapshot or the schema changed; the others update when shown.
    func refreshQueries(schemaChanged: Bool) {
        for query in queries {
            guard let result = query.result, !query.isRunning else { continue }
            if query.id != activeQueryID {
                result.grid.markNeedsReload()
            } else if schemaChanged || result.prepared.isSnapshot {
                run(result.prepared.statement, in: query, keeping: result.grid.spec)
            } else {
                result.grid.databaseDidChange()
            }
        }
    }

    /// Stops what Stop (⌘.) stops: a query that's running, or else a sort or filter.
    func stop() {
        if let query = activeQuery, query.isRunning {
            query.cancel()
        } else {
            cancelQuery()
        }
    }

    var canStop: Bool { isRunningQuery || grid?.isApplyingQuery == true }

    // MARK: History and saving

    private func recordHistory(_ statement: String) {
        queryHistory.removeAll { $0.sql == statement }
        queryHistory.insert(QueryHistoryEntry(sql: statement, date: .now), at: 0)
        if queryHistory.count > QueryStore.historyLimit { queryHistory.removeLast(queryHistory.count - QueryStore.historyLimit) }
        saveQueriesSoon()
    }

    func clearHistory() {
        queryHistory = []
        saveQueriesSoon()
    }

    func loadQueries() {
        let contents = queryStore.load()
        queries = contents.queries.map(QueryEditor.init)
        queries.forEach(observe)
        queryHistory = contents.history
    }

    /// Saves after typing pauses, rather than on every keystroke.
    func saveQueriesSoon() {
        tasks[.querySave] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.saveQueries()
        }
    }

    func saveQueries() {
        tasks[.querySave] = nil
        queryStore.save(QueryStore.Contents(queries: queries.map(\.saved), history: queryHistory))
        DatabaseMemory.update(recordID) { $0.holdsWork = !queries.isEmpty }
    }

    // MARK: Diagnostics

    /// Checks the query's SQL once typing pauses.
    private func diagnoseSoon(_ query: QueryEditor) {
        guard query.id == activeQueryID else { return }
        tasks[.diagnostics] = Task { [weak self, weak query] in
            guard (try? await Task.sleep(for: .milliseconds(400))) != nil, let sql = query?.sql,
                let diagnostics = await self?.diagnostics(for: sql), !Task.isCancelled, let query, query.sql == sql
            else { return }
            query.show(diagnostics)
        }
    }

    private func diagnostics(for sql: String) async -> [SQLDiagnostic]? {
        try? await (backgroundDatabase ?? database).diagnose(sql, catalog: completionCatalog)
    }

    // MARK: Completion

    /// Fills the editor's completions: table names at once, their columns and keys in the background.
    func loadCompletionCatalog() {
        guard tasks[.completions] == nil else { return }
        let relations = schema.tables + schema.views
        completionCatalog = SQLCompletionCatalog(tables: relations.map(\.name))
        let database = backgroundDatabase ?? self.database
        tasks[.completions] = Task { [weak self] in
            // Tables whose module is missing can't be described; their names still complete.
            guard let descriptions = try? await database.describeEach(relations) else { return }
            guard let self else { return }
            completionCatalog = SQLCompletionCatalog(names: relations.map(\.name), describing: descriptions)
            // The names to suggest are known now.
            if let activeQuery { diagnoseSoon(activeQuery) }
        }
    }
}
