import AppKit
import Foundation
import Observation
import SQLiteCore

/// What the detail area shows for the selected table.
enum DetailMode: String, CaseIterable, Codable {
    case data, structure
}

/// Browsing state for one open database window.
@Observable
final class DatabaseSession {
    let opened: OpenedDatabase
    let documentCreatedAt: ContinuousClock.Instant

    var database: SQLiteDatabase { opened.database }
    var schema: DatabaseSchema { opened.schema }
    var openMode: OpenMode { opened.fallbackReason == nil ? opened.requestedMode : .immutable }

    var selection: TableSummary.ID? {
        didSet {
            if selection != oldValue {
                notice = nil
                loadSelection()
            }
        }
    }

    var detailMode = DetailMode.data
    var showsInspector = false
    var showsCommandPalette = false
    /// Tables, views and (once loaded) their columns, for the command palette.
    private(set) var paletteItems: [PaletteItem] = []
    /// The selected table's rows, kept while a query is showing.
    private(set) var tableGrid: GridModel?
    /// The rows on screen: the selected query's, or the selected table's.
    var grid: GridModel? {
        if let activeQuery { return activeQuery.result?.grid }
        return tableGrid
    }
    private(set) var structure: TableStructure?
    private(set) var structureError: String?
    /// The toolbar's filter field, showing the grid's filters.
    let filterBar = FilterBarModel()
    /// Bumped by Edit ▸ Filter Rows to move focus to the filter field.
    private(set) var filterFocusRequests = 0

    func focusFilter() { filterFocusRequests += 1 }
    private(set) var selectedDescription: TableDescription?
    private(set) var selectionError: String?
    private(set) var rowCountBadges: [TableSummary.ID: RowCount] = [:]

    @ObservationIgnored private var selectionTask: Task<Void, Never>?
    @ObservationIgnored private var structureTask: Task<Void, Never>?
    /// Places visited before the current one, for Back (⌘[), and after it, for Forward (⌘]).
    private(set) var backStack: [Place] = []
    private(set) var forwardStack: [Place] = []
    /// The foreign key followed to reach the rows on screen, while they're still those rows.
    private(set) var arrival: Arrival?
    /// Why the last thing asked for couldn't be done, shown briefly over the grid.
    private(set) var notice: Notice?

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    /// A table or query with a sort and filter, as Back and Forward return to it.
    struct Place {
        enum Target: Equatable {
            case table(TableSummary.ID)
            case query(QueryEditor.ID)
        }

        var target: Target
        /// `nil` for a query that hasn't run.
        var spec: QuerySpec?
        /// The focused row and column, selected again on return.
        var focus: (row: Int, column: String)?
        var arrival: Arrival?
    }

    /// How a followed foreign key led to the rows on screen.
    struct Arrival: Equatable {
        var table: TableSummary.ID
        var filters: [Filter]
        /// The key's table and columns, as `books.author_id`.
        var origin: String
        var destination: String
    }

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        var message: String
    }

    /// Descriptions of tables a foreign key refers to, which don't change while the database is open.
    @ObservationIgnored private var describedTables: [TableSummary.ID: TableDescription] = [:]

    /// The queries in the sidebar, in order, and the one showing instead of a table.
    var queries: [QueryEditor] = []
    var activeQueryID: QueryEditor.ID?
    /// Statements run in this database, newest first.
    var queryHistory: [QueryHistoryEntry] = []
    var completionCatalog = SQLCompletionCatalog()
    @ObservationIgnored let queryStore: QueryStore
    @ObservationIgnored var querySaveTask: Task<Void, Never>?
    @ObservationIgnored var completionTask: Task<Void, Never>?
    /// A sort and filter for a table that's still loading, applied when its grid is installed.
    @ObservationIgnored private var pendingSpec: (id: TableSummary.ID, make: (TableDescription) -> Destination?)?
    @ObservationIgnored private var badgeTask: Task<Void, Never>?
    @ObservationIgnored private var paletteColumnsTask: Task<Void, Never>?
    @ObservationIgnored var copyTask: Task<Void, Never>?
    /// The export in progress, or the last one for a few seconds after it finishes.
    var export: ExportJob?
    /// Long scans (anchors, counts) run here so they never block page fetches.
    @ObservationIgnored let backgroundDatabase: SQLiteDatabase?
    @ObservationIgnored private var reportedFirstRows = false
    @ObservationIgnored private var consumedInitialTable = false
    @ObservationIgnored private var appliedLaunchSpec = false
    /// The selection whose grid is loaded or loading; `nil` before the first load. Guards against
    /// `didSet` and the initializer both loading the initial selection.
    @ObservationIgnored private var loadedSelection: TableSummary.ID??

    var selectedTableName: String? {
        schema.all.first { $0.id == selection }?.name
    }

    init(opened: OpenedDatabase, documentCreatedAt: ContinuousClock.Instant, reselect: String?) {
        self.opened = opened
        self.documentCreatedAt = documentCreatedAt
        self.backgroundDatabase = try? opened.database.makeBackgroundConnection()
        self.queryStore = QueryStore(database: opened.database.url)
        let preferred = reselect ?? LaunchOptions.initialTable
        let initial = opened.schema.all.first { $0.name == preferred } ?? opened.schema.tables.first ?? opened.schema.views.first
        self.selection = initial?.id
        filterBar.onApply = { [weak self] in self?.detailMode = .data }
        loadSelection()
        loadBadges()
        loadQueries()
    }

    func summary(for id: TableSummary.ID?) -> TableSummary? {
        schema.all.first { $0.id == id }
    }

    func summary(named name: String) -> TableSummary? {
        schema.all.first { $0.name == name } ?? schema.all.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Selects a table by name, for example the target of a foreign key.
    func select(tableNamed name: String) {
        guard let summary = summary(named: name) else { return }
        selection = summary.id
    }

    private func loadSelection() {
        guard loadedSelection != .some(selection) else { return }
        loadedSelection = .some(selection)
        selectionTask?.cancel()
        selectionError = nil
        loadStructure()
        guard let summary = summary(for: selection) else {
            install(nil)
            return
        }
        // The reader already prepared the first table; use it without another round trip.
        if let initial = opened.initialTable, !consumedInitialTable, initial.description.summary.id == summary.id {
            consumedInitialTable = true
            install(initial)
            return
        }
        let database = self.database
        selectionTask = Task {
            do {
                let prepared = try await PreparedTable.prepare(summary, database: database)
                try Task.checkCancellation()
                install(prepared)
            } catch is CancellationError {
            } catch {
                install(nil)
                selectionError = error.localizedDescription
                if case .missingModule = error as? SQLiteCoreError { detailMode = .structure }
            }
        }
    }

    private func loadStructure() {
        structureTask?.cancel()
        structure = nil
        structureError = nil
        guard let summary = summary(for: selection) else { return }
        let database = self.database
        structureTask = Task {
            do {
                let loaded = try await database.structure(of: summary)
                try Task.checkCancellation()
                structure = loaded
            } catch is CancellationError {
            } catch {
                structureError = error.localizedDescription
            }
        }
    }

    private func install(_ prepared: PreparedTable?) {
        tableGrid?.stop()
        guard let prepared else {
            tableGrid = nil
            selectedDescription = nil
            attachFilterBar(nil)
            return
        }
        let model = GridModel(prepared: prepared, database: database, backgroundDatabase: backgroundDatabase, session: self)
        if !reportedFirstRows {
            reportedFirstRows = true
            let table = prepared.description.ref.name
            model.onFirstRows = { [weak self] stages in self?.reportFirstRows(table: table, stages: stages) }
        }
        selectedDescription = prepared.description
        tableGrid = model
        attachFilterBar(model)
        // A jump's destination applies only to the table it was for, even if another was chosen since.
        let pending = pendingSpec
        pendingSpec = nil
        if let pending, pending.id == prepared.description.summary.id {
            if let destination = pending.make(prepared.description) {
                // Applying the spec the grid already has changes nothing, so start it here.
                if destination.spec == model.spec { model.start() }
                apply(destination, to: model)
                return
            }
        }
        if let spec = launchSpec(for: model) {
            model.apply(spec)
            attachFilterBar(model)
        } else {
            model.start()
        }
    }

    /// The sort and filter given on the command line, for the first grid only.
    private func launchSpec(for model: GridModel) -> QuerySpec? {
        guard !appliedLaunchSpec else { return nil }
        appliedLaunchSpec = true
        var spec = model.spec
        spec.sort = LaunchOptions.initialSort.map { [$0] } ?? []
        if let text = LaunchOptions.initialFilter, let filter = filterBar.filter(for: text) {
            spec.filters = [filter]
        }
        return spec == model.spec ? nil : spec
    }

    /// Fills the sidebar's row counts with cheap estimates, without scanning any table.
    private func loadBadges() {
        let database = self.database
        let tables = Array(schema.tables.prefix(500))
        badgeTask = Task {
            for summary in tables {
                guard !Task.isCancelled else { return }
                guard let description = try? await database.describe(summary),
                    let count = try? await database.estimatedRowCount(description)
                else { continue }
                if rowCountBadges[summary.id]?.isExact != true {
                    rowCountBadges[summary.id] = count
                }
            }
        }
    }

    // MARK: Command palette

    func showCommandPalette() {
        showsCommandPalette = true
        if paletteItems.isEmpty { paletteItems = schema.all.map(PaletteItem.relation) }
        guard paletteColumnsTask == nil else { return }
        let database = backgroundDatabase ?? self.database
        let tables = schema.all.filter { $0.kind != .shadow }
        paletteColumnsTask = Task { [weak self] in
            var columns: [PaletteItem] = []
            for table in tables {
                // Tables whose module is missing can't be described; they stay searchable by name.
                guard let description = try? await database.describe(table) else { continue }
                columns += description.browsableColumns.map { PaletteItem.column($0, of: table) }
            }
            guard let self else { return }
            paletteItems = schema.all.map(PaletteItem.relation) + columns
        }
    }

    /// Shows the palette's choice: a table, or a column of one (selecting a row and focusing it).
    func open(_ item: PaletteItem) {
        showsCommandPalette = false
        detailMode = .data
        if item.kind == .column {
            if activeQuery == nil, selection == item.tableID, let grid = tableGrid {
                grid.requestSelection(row: grid.focus?.row ?? 0, column: item.name)
                return
            }
            remember()
            show(item.tableID) { description in (QuerySpec(table: description.ref), (row: 0, column: item.name)) }
        } else if activeQuery != nil || selection != item.tableID {
            remember()
            showTable(item.tableID)
        }
    }

    /// Adds where the window is now to the Back list, before going somewhere new.
    private func remember() {
        if let place = currentPlace() { backStack.append(place) }
        forwardStack = []
        arrival = nil
    }

    private func currentPlace() -> Place? {
        if let activeQuery {
            let grid = activeQuery.result?.grid
            let focus = grid?.focus.map { (row: $0.row, column: grid!.columns[$0.column].name) }
            return Place(target: .query(activeQuery.id), spec: grid?.spec, focus: focus, arrival: nil)
        }
        guard let grid = tableGrid, let selection else { return nil }
        let focus = grid.focus.map { (row: $0.row, column: grid.columns[$0.column].name) }
        return Place(target: .table(selection), spec: grid.spec, focus: focus, arrival: arrival)
    }

    func goBack() {
        guard let place = backStack.popLast() else { return }
        if let current = currentPlace() { forwardStack.append(current) }
        go(to: place)
    }

    func goForward() {
        guard let place = forwardStack.popLast() else { return }
        if let current = currentPlace() { backStack.append(current) }
        go(to: place)
    }

    private func go(to place: Place) {
        detailMode = .data
        arrival = place.arrival
        let selection = place.focus.map { (row: $0.row, column: Optional($0.column)) }
        switch place.target {
        case .table(let id):
            guard let spec = place.spec else { return }
            show(id) { _ in (spec, selection) }
        case .query(let id):
            guard queries.contains(where: { $0.id == id }) else { return }
            showQuery(id)
            if let grid = activeQuery?.result?.grid, let spec = place.spec, spec.table == grid.spec.table {
                apply((spec, selection), to: grid)
            }
        }
    }

    // MARK: Notices

    /// Says briefly, over the grid, why something couldn't be done; VoiceOver reads it too.
    func showNotice(_ message: String) {
        notice = Notice(message: message)
        NSAccessibility.post(
            element: NSApp.mainWindow ?? NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    func dismissNotice(_ id: Notice.ID) {
        if notice?.id == id { notice = nil }
    }

    func clearNotice() { notice = nil }

    // MARK: Foreign keys

    /// The foreign keys `column` of `grid` is part of: usually one, but a column can be in several.
    func foreignKeys(of grid: GridModel, column: Int) -> [ForeignKeyInfo] {
        let name = grid.columns[column].name
        return grid.description.foreignKeys.filter { $0.originColumns.contains(name) }
    }

    /// The foreign key that led to `grid`'s rows, while it still shows them.
    func arrival(for grid: GridModel) -> Arrival? {
        guard let arrival, arrival.table == grid.description.summary.id, arrival.filters == grid.spec.filters else { return nil }
        return arrival
    }

    /// Opens the row that a foreign-key cell refers to: the referenced table, filtered to the
    /// key's values as they're stored. Back (⌘[) returns. `key` (a ``ForeignKeyInfo/id``) picks
    /// one of the column's keys when it's part of several; otherwise the first is followed. When
    /// the key refers to nothing (a NULL) or can't be followed, a notice says why.
    func followForeignKey(grid: GridModel, row: Int, column: Int, key: Int? = nil) {
        let name = grid.columns[column].name
        guard let fk = foreignKeys(of: grid, column: column).first(where: { key == nil || $0.id == key }) else { return }
        guard let destination = summary(named: fk.destinationTable) else {
            return showNotice("\(name) refers to \(fk.destinationTable), but this database has no table by that name.")
        }
        guard let locator = grid.locator(forRow: row) else {
            return showNotice("This row is still loading. Try again in a moment.")
        }
        let database = self.database
        let query = grid.query
        let origin = Self.originName(of: fk, in: grid.description)
        Task {
            do {
                // Whole values: a preview of a long TEXT or BLOB key wouldn't match.
                var cells: [Cell] = []
                for column in fk.originColumns {
                    guard let cell = try await database.fetchCell(query, column: column, at: locator) else {
                        return showNotice("This row no longer exists.")
                    }
                    cells.append(cell)
                }
                if let null = zip(fk.originColumns, cells).first(where: { $0.1.storageClass == .null }) {
                    return showNotice("\(null.0) is NULL, so this row doesn’t refer to a row in \(fk.destinationTable).")
                }
                let table = try await description(of: destination)
                guard let filters = fk.filters(matching: cells.map(\.value), in: table) else {
                    return showNotice("\(origin) can’t be followed: \(fk.destinationTable) has no primary key or matching columns for it.")
                }
                remember()
                arrival = Arrival(table: destination.id, filters: filters, origin: origin, destination: destination.name)
                detailMode = .data
                show(destination.id) { description in
                    (QuerySpec(table: description.ref, filters: filters), (row: 0, column: filters.first?.column))
                }
            } catch is CancellationError {
            } catch {
                showNotice(error.localizedDescription)
            }
        }
    }

    /// What a foreign key in a row refers to, for the inspector.
    enum Reference: Equatable {
        /// The referenced row, with a short label when it has text to show.
        case row(table: String, label: String?)
        /// No row has the key's values.
        case missing(table: String)
    }

    /// What the foreign key in `column` refers to, given the row's `cells` in `grid`'s column
    /// order. `nil` when there's nothing to show: a NULL, a value cut short in `cells`, or a key
    /// that can't be followed.
    func reference(grid: GridModel, cells: [Cell], column: Int) async -> Reference? {
        guard let fk = foreignKeys(of: grid, column: column).first, let destination = summary(named: fk.destinationTable)
        else { return nil }
        var keyCells: [Cell] = []
        for origin in fk.originColumns {
            guard let index = grid.columns.firstIndex(where: { $0.name == origin }), index < cells.count,
                !cells[index].isTruncated, cells[index].storageClass != .null
            else { return nil }
            keyCells.append(cells[index])
        }
        guard let table = try? await description(of: destination),
            let filters = fk.filters(matching: keyCells.map(\.value), in: table),
            let query = try? BrowseQuery(table, spec: QuerySpec(table: table.ref, filters: filters)),
            let page = try? await database.fetchPage(query, start: .first, limit: 1)
        else { return nil }
        guard let row = page.rows.first else { return .missing(table: destination.name) }
        return .row(table: destination.name, label: Self.label(for: row, columns: query.columns, excluding: filters.compactMap(\.column)))
    }

    /// A table a foreign key refers to, described once.
    private func description(of summary: TableSummary) async throws -> TableDescription {
        if let described = describedTables[summary.id] { return described }
        let described = try await database.describe(summary)
        describedTables[summary.id] = described
        return described
    }

    /// `books.author_id`, or `books (isbn, printing)` for a key of several columns.
    static func originName(of fk: ForeignKeyInfo, in table: TableDescription) -> String {
        fk.originColumns.count == 1
            ? "\(table.ref.name).\(fk.originColumns[0])"
            : "\(table.ref.name) (\(fk.originColumns.joined(separator: ", ")))"
    }

    private static let labelColumns: Set<String> = [
        "name", "title", "label", "display_name", "displayname", "full_name", "fullname", "username", "email",
    ]

    /// A few words for a row: its `name`, `title` or similar, or else its first other text as
    /// `column: value`. Columns in `key` are left out; they're what the user already sees.
    static func label(for row: [Cell], columns: [String], excluding key: [String]) -> String? {
        func text(at index: Int) -> String? {
            guard index < row.count, row[index].storageClass == .text else { return nil }
            let string = row[index].value.plainText
            guard !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return CellFormatter.singleLine(string, truncated: row[index].isTruncated)
        }
        let lowered = columns.map { $0.lowercased() }
        if let index = lowered.firstIndex(where: labelColumns.contains), let label = text(at: index) { return label }
        let keyColumns = Set(key.map { $0.lowercased() })
        for index in columns.indices where !keyColumns.contains(lowered[index]) {
            if let label = text(at: index) { return "\(columns[index]): \(label)" }
        }
        return nil
    }

    /// What to show after a jump: a sort and filter, and the row to select once it loads.
    typealias Destination = (spec: QuerySpec, selection: (row: Int, column: String?)?)

    func show(_ id: TableSummary.ID, make: @escaping (TableDescription) -> Destination?) {
        notice = nil
        leaveQuery()
        if selection == id, let grid = tableGrid {
            if let destination = make(grid.description) {
                apply(destination, to: grid)
            }
        } else {
            pendingSpec = (id, make)
            selection = id
        }
    }

    func apply(_ destination: Destination, to grid: GridModel) {
        grid.apply(destination.spec)
        attachFilterBar(grid)
        if let selection = destination.selection {
            grid.requestSelection(row: selection.row, column: selection.column)
        }
    }

    /// Points the toolbar's filter field at `grid` if it's the grid on screen, and not, say, a
    /// table that finished loading while a query is showing.
    func attachFilterBar(_ grid: GridModel?) {
        if grid === self.grid { filterBar.attach(grid) }
    }

    /// Stops a sort or filter that's still running and goes back to the last finished one.
    func cancelQuery() {
        guard let grid else { return }
        grid.cancelQuery()
        filterBar.attach(grid)
    }

    /// Called when a grid learns the exact count of its table.
    func noteRowCount(_ count: RowCount, for id: TableSummary.ID) {
        guard summary(for: id) != nil else { return }
        if count.isExact || rowCountBadges[id] == nil {
            rowCountBadges[id] = count
        }
    }

    private func reportFirstRows(table: String, stages: [String: Double]) {
        Telemetry.report(
            "FIRST_ROWS",
            [
                "file": database.url.lastPathComponent,
                "table": table,
                "gridStagesMs": stages,
                "sinceDocumentCreatedMs": Telemetry.milliseconds(ContinuousClock.now - documentCreatedAt),
                "sinceProcessStartMs": (Date.now.timeIntervalSince(Telemetry.processStart) * 1_000).rounded(toPlaces: 1),
                "openStepsMs": Dictionary(uniqueKeysWithValues: opened.steps.map { ($0.name, $0.milliseconds) }),
            ])
        if LaunchOptions.quitsWhenDone, LaunchOptions.scrollBenchmarkSeconds == nil {
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                NSApplication.shared.terminate(nil)
            }
        }
    }

    func close() {
        copyTask?.cancel()
        export?.cancel()
        selectionTask?.cancel()
        structureTask?.cancel()
        badgeTask?.cancel()
        completionTask?.cancel()
        tableGrid?.stop()
        for query in queries { query.close() }
        if querySaveTask != nil { saveQueries() }
    }
}
