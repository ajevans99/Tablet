import AppIntents
import Foundation
import Observation
import SQLiteCore

#if os(macOS)
import AppKit
#endif

/// What the detail area shows for the selected table.
enum DetailMode: String, CaseIterable, Codable {
    case data, structure, diagram
}

/// Browsing state for one open database window.
@Observable
final class DatabaseSession {
    /// The connection and what was learned opening it; replaced when the document reads the file
    /// again (``reopen(_:)``).
    private(set) var opened: OpenedDatabase
    let documentCreatedAt: ContinuousClock.Instant

    var database: SQLiteDatabase { opened.database }
    /// The tables and views, read again when the database's schema changes.
    private(set) var schema: DatabaseSchema
    /// The Core Data model of the store, read again with the schema; `nil` for other databases.
    private(set) var coreData: CoreDataStore?
    var openMode: OpenMode { opened.fallbackReason == nil ? opened.requestedMode : .immutable }

    var selection: TableSummary.ID? {
        didSet {
            if selection != oldValue {
                notice = nil
                loadSelection()
            }
        }
    }

    var detailMode = DetailMode.data {
        didSet {
            if detailMode != oldValue, detailMode != .data { Analytics.send(.viewShown(detailMode)) }
        }
    }
    var showsInspector = false {
        // Someone's own choice replaces the one that's waiting for a wider window.
        didSet { if showsInspector != oldValue { savedInspector = nil } }
    }
    /// Whether the inspector was showing the last time, until ``restoreInspector(fits:)`` shows it.
    @ObservationIgnored var savedInspector: Bool?
    var inspectorPane = InspectorPane.last {
        didSet { if inspectorPane != oldValue { InspectorPane.last = inspectorPane } }
    }
    var showsSidebar = true
    /// Whether the sidebar, on iPhone, went back to having nothing selected.
    var isSidebarSelectionCleared = false
    #if !os(macOS)
    /// The comparison Compare With… opened.
    var comparison: ComparisonModel?
    var showsSettings = false
    /// Whether a query's results are in a sheet, which other sheets and alerts then come from.
    var showsResultsSheet = false
    #endif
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
    /// Bumped by Edit > Filter Rows to move focus to the filter field.
    private(set) var filterFocusRequests = 0

    func focusFilter() { filterFocusRequests += 1 }
    private(set) var selectedDescription: TableDescription?
    private(set) var selectionError: String?
    private(set) var rowCountBadges: [TableSummary.ID: RowCount] = [:]

    /// What the window does in the background; see ``Work``.
    @ObservationIgnored var tasks = TaskSlots<Work>()

    enum Work: Hashable {
        case selection, structure, badges, paletteColumns, completions, copy, querySave
        case watch, file, refresh, exportStatus, memory, diagnostics
        /// Following a foreign key, or showing the rows that refer to one. A newer jump
        /// replaces one still reading its row.
        case navigation
    }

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
        /// Where the jump started: the key's table and columns, as `books.author_id`, or for
        /// ``isReferrers``, the referenced row, as `authors (id = 7)`.
        var origin: String
        var destination: String
        /// The rows shown refer to the origin row (Referenced By), rather than being the row a
        /// key refers to.
        var isReferrers = false
    }

    struct Notice: Identifiable, Equatable {
        enum Kind {
            /// Why something couldn't be done.
            case problem
            /// That something worked, such as a copy. Goes away sooner.
            case confirmation
        }

        let id = UUID()
        var message: String
        var kind = Kind.problem
    }

    /// An alert the window shows on iPhone, iPad and Apple Vision Pro. The Mac shows a sheet.
    struct Alert: Identifiable {
        let id = UUID()
        var title: String
        var message: String
    }

    var alert: Alert?
    #if !os(macOS)
    /// Compare With… asks for the other file in the document browser.
    var isChoosingComparisonFile = false
    #endif

    /// Descriptions of tables a foreign key refers to, kept until the schema changes.
    @ObservationIgnored private var describedTables: [TableSummary.ID: TableDescription] = [:]
    /// The foreign keys that refer to each table, kept until the schema changes.
    @ObservationIgnored private var incomingKeys: [TableSummary.ID: [IncomingForeignKey]] = [:]
    /// Counts the rows referring to the inspected row, so the counts never wait behind the grid's.
    @ObservationIgnored private var referrersDatabase: SQLiteDatabase?
    /// Reads column statistics, which can take seconds, without holding up anything else.
    @ObservationIgnored private var statisticsDatabase: SQLiteDatabase?

    /// The queries in the sidebar, in order, and the one showing instead of a table.
    var queries: [QueryEditor] = []
    var activeQueryID: QueryEditor.ID?
    /// Statements run in this database, newest first.
    var queryHistory: [QueryHistoryEntry] = []
    var completionCatalog = SQLCompletionCatalog()
    @ObservationIgnored let queryStore: QueryStore
    /// The database's record in ``DatabaseMemory``.
    @ObservationIgnored let recordID: DatabaseRecord.ID
    /// Where the database was before, if it was renamed or moved since it was last open.
    @ObservationIgnored private var movedFrom: String?

    enum MissingFile { case gone, inTrash }
    /// Whether the database's file went away while it was open.
    private(set) var missingFile: MissingFile?
    /// Access to the place the file moved to while it was open.
    @ObservationIgnored private var movedAccess: URL?
    /// A sort and filter for a table that's still loading, applied when its grid is installed.
    /// `flashes` lights the selected row, for a jump the user made.
    @ObservationIgnored private var pendingSpec: (id: TableSummary.ID, make: (TableDescription) -> Destination?, flashes: Bool)?
    /// Whether a table is loading that will get a sort, a filter or a focused cell.
    var hasPendingDestination: Bool { pendingSpec != nil }
    /// The export in progress, or the last one for a few seconds after it finishes.
    var export: ExportJob?
    /// Reads every table's columns for the palette and completions, so they never wait behind
    /// the grid's pages.
    @ObservationIgnored private(set) var backgroundDatabase: SQLiteDatabase?
    /// The watcher's connection, also used to read what changed, so a refresh never waits behind
    /// a page being read on the main connection.
    @ObservationIgnored private var watcher: SQLiteDatabase?
    /// Whether the refresh running checks the schema too.
    @ObservationIgnored private var refreshingSchema = false
    /// A change seen while a refresh was running, to refresh for once it finishes; `true` if the
    /// schema changed. Merged rather than replaced, so a schema change is never lost.
    @ObservationIgnored private var queuedRefresh: Bool?
    /// When the database last changed under the window and what's on screen was read again.
    private(set) var lastRefresh: Date?
    /// Goes up each time the rows may have changed (a refresh or the file reopened), for views
    /// that read the database themselves.
    private(set) var dataVersion = 0
    @ObservationIgnored private var reportedFirstRows = false
    @ObservationIgnored private var consumedInitialTable = false
    @ObservationIgnored private var appliedLaunchSpec = false
    /// The selection whose grid is loaded or loading; `nil` before the first load. Guards against
    /// `didSet` and the initializer both loading the initial selection.
    @ObservationIgnored private var loadedSelection: TableSummary.ID??

    /// The database's entry in the ``DatabaseLibrary``, once it's recorded.
    var libraryID: UUID?

    /// The table on screen, for Siri and Apple Intelligence.
    var tableEntityIdentifier: EntityIdentifier? {
        guard let libraryID, activeQuery == nil, let name = selectedTableName else { return nil }
        return EntityIdentifier(for: TableEntity.self, identifier: "\(libraryID.uuidString):\(name)")
    }

    var selectedTableName: String? {
        schema.all.first { $0.id == selection }?.name
    }

    init(opened: OpenedDatabase, documentCreatedAt: ContinuousClock.Instant) {
        self.opened = opened
        self.schema = opened.schema
        self.coreData = opened.coreData
        self.documentCreatedAt = documentCreatedAt
        self.backgroundDatabase = try? opened.database.makeBackgroundConnection()
        let (record, movedFrom) = DatabaseMemory.open(opened.database.url)
        self.recordID = record.id
        self.movedFrom = movedFrom
        self.queryStore = DatabaseMemory.queryStore(for: record.id)
        let preferred = IntentNavigator.shared.claimTable(for: opened.database.url) ?? LaunchOptions.initialTable
        let initial = opened.schema.all.first { $0.name == preferred } ?? opened.schema.firstShown(coreData: opened.coreData)
        self.selection = initial?.id
        filterBar.onApply = { [weak self] in self?.detailMode = .data }
        filterBar.describe = { [weak self] phrase in try await self?.describedFilters(phrase) ?? .init() }
        filterBar.onFailure = { [weak self] message in self?.showNotice(message) }
        loadSelection()
        loadBadges()
        loadQueries()
        startWatching()
        startWatchingFile()
        IntentNavigator.shared.register(self)
        if preferred == nil, let window = record.window, let state = try? JSONDecoder().decode(WindowState.self, from: window) {
            restore(state)
        }
    }

    /// Remembers the database, so Shortcuts and Siri can use it.
    func recordInLibrary() {
        let url = database.url
        let schema = schema
        let coreData = coreData
        let movedFrom = movedFrom
        Task.detached(priority: .utility) { [weak self] in
            let id = DatabaseLibrary.shared.record(url, movedFrom: movedFrom, schema: schema, coreData: coreData)
            await MainActor.run { self?.libraryID = id }
        }
    }

    func summary(for id: TableSummary.ID?) -> TableSummary? {
        schema.all.first { $0.id == id }
    }

    func summary(named name: String) -> TableSummary? {
        schema.all.first { $0.name == name } ?? schema.all.first { $0.name.isSameSQLName(as: name) }
    }

    /// Selects a table by name, for example the target of a foreign key.
    func select(tableNamed name: String) {
        guard let summary = summary(named: name) else { return }
        selection = summary.id
    }

    private func loadSelection() {
        guard loadedSelection != .some(selection) else { return }
        loadedSelection = .some(selection)
        tasks[.selection] = nil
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
        tasks[.selection] = Task {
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
        tasks[.structure] = nil
        structure = nil
        structureError = nil
        guard let summary = summary(for: selection) else { return }
        let database = self.database
        tasks[.structure] = Task {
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

    /// Shows what the launch options ask for, once the first table has rows.
    private func applyLaunchOptions() {
        if let focus = LaunchOptions.initialFocus, let grid = tableGrid,
            grid.columns.contains(where: { $0.name == focus.column })
        {
            grid.requestSelection(row: focus.row, column: focus.column)
        }
        switch LaunchOptions.initialPane {
        case "structure": detailMode = .structure
        case "diagram": detailMode = .diagram
        case "inspector": showsInspector = true
        default: break
        }
        if let description = LaunchOptions.initialDescription {
            let query = newQuery()
            query.assistant.request = description
            writeQuery(query)
        }
        if let sql = LaunchOptions.initialQuery {
            let query = newQuery(sql: sql)
            if let name = LaunchOptions.initialQueryName { query.name = name }
            runQuery()
            if let change = LaunchOptions.initialChange {
                query.assistant.panel = .request
                query.assistant.request = change
            }
            #if !os(macOS)
            Task {
                try? await Task.sleep(for: .seconds(1))
                Platform.dismissKeyboard()
            }
            #endif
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
        let model = GridModel(prepared: prepared, database: database, session: self)
        if !reportedFirstRows {
            reportedFirstRows = true
            let table = prepared.description.ref.name
            model.onFirstRows = { [weak self] stages in
                self?.reportFirstRows(table: table, stages: stages)
                self?.applyLaunchOptions()
            }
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
                apply(destination, to: model, flashes: pending.flashes)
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

    /// Fills the sidebar's row counts with cheap estimates, without scanning any table. After
    /// another app `changed` the database, exact counts are out of date too, except the one the
    /// table on screen is about to count again.
    private func loadBadges(changed: Bool = false) {
        let database = watcher ?? self.database
        let tables = Array(schema.tables.prefix(500))
        let recounting = activeQueryID == nil && tableGrid?.spec.isFiltered == false ? tableGrid?.description.summary.id : nil
        tasks[.badges] = Task {
            for summary in tables {
                guard !Task.isCancelled else { return }
                guard let description = try? await database.describe(summary),
                    let count = try? await database.estimatedRowCount(description)
                else { continue }
                if changed ? summary.id != recounting : rowCountBadges[summary.id]?.isExact != true {
                    rowCountBadges[summary.id] = count
                }
            }
        }
    }

    // MARK: Command palette

    func showCommandPalette() {
        showsCommandPalette = true
        let coreData = coreData
        if paletteItems.isEmpty { paletteItems = schema.all.map { PaletteItem.relation($0, coreData: coreData) } }
        guard tasks[.paletteColumns] == nil else { return }
        let database = backgroundDatabase ?? self.database
        let tables = schema.all.filter { $0.kind != .shadow }
        tasks[.paletteColumns] = Task { [weak self] in
            // Tables whose module is missing can't be described; they stay searchable by name.
            guard let descriptions = try? await database.describeEach(tables) else { return }
            let columns = descriptions.flatMap { description in
                description.browsableColumns.map { PaletteItem.column($0, of: description.summary, coreData: coreData) }
            }
            guard let self else { return }
            paletteItems = schema.all.map { PaletteItem.relation($0, coreData: coreData) } + columns
        }
    }

    /// Shows the palette's choice: a table, or a column of one (selecting a row and focusing it).
    func open(_ item: PaletteItem) {
        showsCommandPalette = false
        detailMode = .data
        if item.kind == .column {
            if activeQuery == nil, selection == item.tableID, let grid = tableGrid {
                grid.requestSelection(row: grid.focus?.row ?? 0, column: item.columnName, flashes: true)
                return
            }
            remember()
            show(item.tableID, flashes: true) { description in (QuerySpec(table: description.ref), (row: 0, column: item.columnName)) }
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
        Platform.play(.selection)
        go(to: place)
    }

    func goForward() {
        guard let place = forwardStack.popLast() else { return }
        if let current = currentPlace() { backStack.append(current) }
        Platform.play(.selection)
        go(to: place)
    }

    private func go(to place: Place) {
        detailMode = .data
        arrival = place.arrival
        let selection = place.focus.map { (row: $0.row, column: Optional($0.column)) }
        switch place.target {
        case .table(let id):
            guard let spec = place.spec else { return }
            show(id, flashes: true) { _ in (spec, selection) }
        case .query(let id):
            guard queries.contains(where: { $0.id == id }) else { return }
            showQuery(id)
            if let grid = activeQuery?.result?.grid, let spec = place.spec, spec.table == grid.spec.table {
                apply((spec, selection), to: grid, flashes: true)
            }
        }
    }

    // MARK: Notices

    /// Says briefly, over the grid, why something couldn't be done; VoiceOver reads it too.
    func showNotice(_ message: String) {
        notice = Notice(message: message)
        Platform.announce(message)
        Platform.play(.warning)
    }

    /// Confirms briefly, over the grid, that something worked, such as a copy.
    func showConfirmation(_ message: String) {
        notice = Notice(message: message, kind: .confirmation)
        Platform.announce(message)
    }

    /// Explains a failure the user needs to act on.
    func presentAlert(_ title: String, message: String) {
        #if os(macOS)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        if let window = NSApp.keyWindow { alert.beginSheetModal(for: window) } else { alert.runModal() }
        #else
        alert = Alert(title: title, message: message)
        #endif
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
        let origin = Self.originName(of: fk, in: grid.description, coreData: coreData)
        tasks[.navigation] = Task {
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
                    return showNotice("Tablet can’t follow \(origin) because \(fk.destinationTable) has no primary key or matching columns for it.")
                }
                remember()
                arrival = Arrival(table: destination.id, filters: filters, origin: origin, destination: destination.name)
                Analytics.send(.relationshipFollowed)
                Platform.play(.impact)
                detailMode = .data
                show(destination.id, flashes: true) { description in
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
        let coreDataTable = coreData?.table(for: destination)
        let name = coreDataTable?.title ?? destination.name
        guard let row = page.rows.first else { return .missing(table: name) }
        let titles = query.columns.map { coreDataTable?.columns[$0]?.name ?? $0 }
        let key = filters.compactMap(\.column).map { coreDataTable?.columns[$0]?.name ?? $0 }
        return .row(table: name, label: Self.label(for: row, columns: titles, excluding: key))
    }

    // MARK: Referenced By

    /// The rows of one table that refer to a row, through one foreign key.
    struct Referrers: Identifiable, Equatable {
        enum Count: Equatable {
            case counting
            /// `more`: at least this many; counting stopped there.
            case rows(Int, more: Bool)
            /// Not counted, for the reason given; the rows can still be shown.
            case notCounted(String)
            /// The row's key is NULL, so no row refers to it.
            case nullKey
        }

        var key: IncomingForeignKey
        var count: Count
        var id: String { key.id }
    }

    /// Counting stops here, so a key with many rows shows "1,000+".
    static let referrerCountLimit = 1_000
    /// Counting the rows of a table larger than this without an index for the key is skipped.
    static let unindexedCountLimit = 200_000

    /// The foreign keys that refer to `grid`'s table: none for a view or a query.
    func incomingForeignKeys(of grid: GridModel) async -> [IncomingForeignKey] {
        let summary = grid.description.summary
        let ref = grid.description.ref
        guard summary.kind == .table, ref.schema == "main", ref.subquery == nil else { return [] }
        if let keys = incomingKeys[summary.id] { return keys }
        let keys = (try? await database.incomingForeignKeys(to: summary.name)) ?? []
        incomingKeys[summary.id] = keys
        return keys
    }

    /// How many rows refer to the row whose `cells` (in `grid`'s column order) are given, through
    /// `key`. Counts on a connection of its own, so it never holds up the grid.
    func countReferrers(_ key: IncomingForeignKey, grid: GridModel, cells: [Cell]) async -> Referrers.Count {
        guard let columns = key.key.resolvedDestinationColumns(in: grid.description) else {
            return .notCounted("\(grid.description.ref.name) has no primary key or matching columns for this key")
        }
        var values: [String: Cell] = [:]
        for column in columns {
            guard let index = grid.columns.firstIndex(where: { $0.name == column }), index < cells.count else {
                return .notCounted("\(column) isn’t shown")
            }
            if cells[index].storageClass == .null { return .nullKey }
            if cells[index].isTruncated { return .notCounted("\(column) is too long to match") }
            values[column] = cells[index]
        }
        guard let filters = key.filters(referringTo: { values[$0]?.value }, in: grid.description),
            let source = summary(named: key.table.name)
        else { return .nullKey }
        do {
            let table = try await description(of: source)
            let query = try BrowseQuery(table, spec: QuerySpec(table: table.ref, filters: filters))
            let estimate = rowCountBadges[source.id]?.value ?? .max
            guard table.canLookUp(filters[0].column ?? "", collation: filters[0].collation) || estimate <= Self.unindexedCountLimit
            else { return .notCounted("\(source.name) is too large to count without an index on this key") }
            let connection = try referrersDatabase ?? database.makeBackgroundConnection()
            referrersDatabase = connection
            let limit = Self.referrerCountLimit
            let count = try await connection.countRows(query, limit: limit + 1)
            return .rows(min(count, limit), more: count > limit)
        } catch is CancellationError {
            return .counting
        } catch {
            return .notCounted(error.localizedDescription)
        }
    }

    /// Shows the rows of `key`'s table that refer to `row` of `grid`. Back (⌘[) returns.
    func showReferrers(_ key: IncomingForeignKey, grid: GridModel, row: Int) {
        guard let source = summary(named: key.table.name) else { return }
        guard let locator = grid.locator(forRow: row) else {
            return showNotice("This row is still loading. Try again in a moment.")
        }
        guard let columns = key.key.resolvedDestinationColumns(in: grid.description) else {
            return showNotice("Tablet can’t follow \(key.name) because \(grid.description.ref.name) has no primary key or matching columns for it.")
        }
        let database = self.database
        let query = grid.query
        let table = grid.description
        tasks[.navigation] = Task {
            do {
                // Whole values: a preview of a long TEXT or BLOB key wouldn't match.
                var values: [String: Cell] = [:]
                for column in columns {
                    guard let cell = try await database.fetchCell(query, column: column, at: locator) else {
                        return showNotice("This row no longer exists.")
                    }
                    values[column] = cell
                }
                guard let filters = key.filters(referringTo: { values[$0]?.value }, in: table) else {
                    return showNotice("No rows refer to this row through \(key.name) because its key is NULL.")
                }
                let described = columns.map { "\($0) = \(values[$0]?.value.plainText ?? "?")" }.joined(separator: ", ")
                remember()
                arrival = Arrival(
                    table: source.id, filters: filters, origin: "\(table.ref.name) (\(described))",
                    destination: source.name, isReferrers: true)
                Analytics.send(.relationshipFollowed)
                Platform.play(.impact)
                detailMode = .data
                show(source.id, flashes: true) { description in
                    (QuerySpec(table: description.ref, filters: filters), (row: 0, column: filters.first?.column))
                }
            } catch is CancellationError {
            } catch {
                showNotice(error.localizedDescription)
            }
        }
    }

    // MARK: Column statistics

    /// Statistics read the first this many matching rows unless asked to read them all.
    static let statisticsRowLimit = 1_000_000

    /// Statistics of `column` over `grid`'s rows, with its filters, on a connection of its own.
    func columnStatistics(grid: GridModel, column: String, allRows: Bool) async throws -> ColumnStatistics {
        let connection = try statisticsDatabase ?? database.makeBackgroundConnection()
        statisticsDatabase = connection
        return try await connection.columnStatistics(grid.query, column: column, limit: allRows ? nil : Self.statisticsRowLimit)
    }

    /// Adds a filter for the rows whose `column` holds one of its commonest values, as stored.
    func filter(_ column: String, to frequent: ColumnStatistics.Frequent) {
        guard let filter = Filter(column: column, equalTo: frequent.value) else { return }
        filterBar.tokens.append(FilterToken(filter: filter))
    }

    /// A table a foreign key refers to, described once.
    private func description(of summary: TableSummary) async throws -> TableDescription {
        if let described = describedTables[summary.id] { return described }
        let described = try await database.describe(summary)
        describedTables[summary.id] = described
        return described
    }

    /// `books.author_id`, or `books (isbn, printing)` for a key of several columns; `Book.writer`
    /// for a Core Data relationship.
    static func originName(of fk: ForeignKeyInfo, in table: TableDescription, coreData: CoreDataStore? = nil) -> String {
        if let coreDataTable = coreData?.table(for: table.summary), fk.originColumns.count == 1,
            let column = coreDataTable.columns[fk.originColumns[0]]
        {
            return "\(column.entity ?? coreDataTable.title).\(column.name)"
        }
        return fk.originColumns.count == 1
            ? "\(table.ref.name).\(fk.originColumns[0])"
            : "\(table.ref.name) (\(fk.originColumns.joined(separator: ", ")))"
    }

    /// What the inspector calls a key that refers to a row: `orders.customer_id`, or
    /// `Book.writer` for a Core Data relationship.
    func name(of key: IncomingForeignKey) -> String {
        guard let table = coreData?.table(named: key.table.name), key.key.originColumns.count == 1,
            let column = table.columns[key.key.originColumns[0]]
        else { return key.name }
        return "\(column.entity ?? table.title).\(column.name)"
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

    /// Shows a table with what `make` gives it. `flashes` lights the selected row, for a jump the
    /// user made, such as following a foreign key.
    func show(_ id: TableSummary.ID, flashes: Bool = false, make: @escaping (TableDescription) -> Destination?) {
        notice = nil
        leaveQuery()
        if selection == id, let grid = tableGrid {
            if let destination = make(grid.description) {
                apply(destination, to: grid, flashes: flashes)
            }
        } else {
            pendingSpec = (id, make, flashes)
            selection = id
        }
    }

    func apply(_ destination: Destination, to grid: GridModel, flashes: Bool = false) {
        grid.apply(destination.spec)
        attachFilterBar(grid)
        if let selection = destination.selection {
            grid.requestSelection(row: selection.row, column: selection.column, flashes: flashes)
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
        #if os(macOS)
        if LaunchOptions.quitsWhenDone, LaunchOptions.scrollBenchmarkSeconds == nil {
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                NSApplication.shared.terminate(nil)
            }
        }
        #endif
    }

    // MARK: Changes

    /// How often an open database is checked for changes.
    static let watchInterval = Duration.seconds(1)

    /// Checks every second whether another connection or process changed the database (its
    /// `PRAGMA data_version` and `schema_version`), and if so reads what's on screen again. Runs on
    /// a connection of its own, so a long scan never delays it. An immutable snapshot can't see
    /// changes, so it isn't watched.
    private func startWatching() {
        tasks[.watch] = nil
        watcher = nil
        guard database.mode != .immutable, let watcher = try? database.makeBackgroundConnection() else { return }
        self.watcher = watcher
        tasks[.watch] = Task { [weak self] in
            var last = try? await watcher.version()
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.watchInterval)
                // While turned off, `last` stays put, so turning it on again catches up at once.
                guard Preferences.refreshesOnChange, let version = try? await watcher.version(), !Task.isCancelled
                else { continue }
                let previous = last
                last = version
                if let previous, previous != version {
                    self?.databaseDidChange(schemaChanged: previous.schema != version.schema)
                }
            }
        }
    }

    /// Notices when the database's file is moved or deleted while it's open, after which SQLite can't
    /// read it; see `SQLiteDatabase.closeAll()`.
    ///
    /// Asking for the file each second is cheap, and also notices a tool like `rm`, which doesn't
    /// tell file presenters.
    private func startWatchingFile() {
        tasks[.file] = Task { [weak self] in
            var wasMissing = false
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.watchInterval)
                guard let self, !Task.isCancelled else { return }
                let isMissing = !database.url.exists
                if isMissing, wasMissing, missingFile != .gone {
                    // Twice in a row, so not between the steps of an app replacing it.
                    await findMovedFile()
                } else if !isMissing, missingFile != nil {
                    await readAgain(from: database.url)
                }
                wasMissing = isMissing
            }
        }
    }

    private func findMovedFile() async {
        let found = DatabaseMemory.locate(recordID)
        if let found, !found.isInTrash {
            let isAccessing = found.startAccessingSecurityScopedResource()
            if await readAgain(from: found) {
                movedAccess?.stopAccessingSecurityScopedResource()
                movedAccess = isAccessing ? found : nil
                Telemetry.report("FILE_MOVED", ["file": found.lastPathComponent, "isSnapshot": opened.fallbackReason != nil])
                return
            }
            if isAccessing { found.stopAccessingSecurityScopedResource() }
        }
        missingFile = found?.isInTrash == true ? .inTrash : .gone
        Telemetry.report("FILE_MISSING", ["file": database.url.lastPathComponent, "inTrash": missingFile == .inTrash])
    }

    /// Opens the database at `url` and shows it here, in place of connections that stopped working
    /// when the file went away.
    @discardableResult
    private func readAgain(from url: URL) async -> Bool {
        tasks[.watch] = nil
        await database.closeAll()
        let reader = DatabaseFileReader(
            mode: opened.requestedMode, requestsSidecarAccess: LaunchOptions.requestsSidecarAccess,
            fallsBackToImmutable: LaunchOptions.fallsBackToImmutable)
        guard case .opened(let opened) = await reader.read(from: url), !Task.isCancelled else { return false }
        reopen(opened)
        return true
    }

    /// Adopts the connection the document opened when it read the file again (another process
    /// wrote to it, or replaced it), keeping the queries, the table, its sort and filter, and the
    /// scroll position, rather than starting the window over. With changes turned off, the rows
    /// on screen stay unless the schema changed under them.
    #if !os(macOS)
    /// Opens the database again from its file, after access to its folder lets SQLite use the
    /// write-ahead log. Keeps the window's tables, queries and place.
    func reopenFromFile() async {
        let reader = DatabaseFileReader(
            mode: opened.requestedMode,
            requestsSidecarAccess: LaunchOptions.requestsSidecarAccess,
            fallsBackToImmutable: LaunchOptions.fallsBackToImmutable
        )
        switch await reader.read(from: database.url) {
        case .opened(let reopened):
            reopen(reopened)
            if reopened.fallbackReason != nil {
                presentAlert(
                    String(localized: "Still Showing a Snapshot"),
                    message: String(localized: "Tablet can read the folder, but SQLite still couldn’t open the write-ahead log.")
                )
            }
        case .failed(let failure):
            presentAlert(failure.title, message: failure.message)
        }
    }
    #endif

    func reopen(_ opened: OpenedDatabase) {
        var schemaChanged = opened.schema != schema
        // A refresh reading through the old connection starts over on the new one.
        let wasRefreshing = tasks[.refresh] != nil
        if wasRefreshing {
            tasks[.refresh] = nil
            schemaChanged = schemaChanged || refreshingSchema || queuedRefresh == true
            queuedRefresh = nil
        }
        let earlierURL = database.url
        self.opened = opened
        missingFile = nil
        if earlierURL.stableFilePath != database.url.stableFilePath {
            movedFrom = earlierURL.stableFilePath
            recordInLibrary()
        }
        DatabaseMemory.renew(recordID, at: database.url)
        coreData = opened.coreData
        backgroundDatabase = try? opened.database.makeBackgroundConnection()
        referrersDatabase = nil
        statisticsDatabase = nil
        dataVersion += 1
        tableGrid?.reconnect(database: database)
        for query in queries {
            query.result?.grid.reconnect(database: database)
        }
        // A table still being prepared on the old connection is prepared again on the new one.
        if let selection, tableGrid?.description.summary.id != selection {
            loadedSelection = nil
            loadSelection()
        }
        // Queries still running on the old connection run again when they finish; see `run`.
        startWatching()
        if schemaChanged || wasRefreshing || Preferences.refreshesOnChange {
            databaseDidChange(schemaChanged: schemaChanged)
        }
    }

    /// Reads again what depends on the database's contents after someone else changed it: the
    /// rows on screen (keeping their sort, filter, selection and scroll position), row counts and
    /// file details, and when `schemaChanged`, the tables and the selected table's columns.
    func databaseDidChange(schemaChanged: Bool) {
        // One refresh at a time: cancelling a slow one for each new change could starve it, and
        // drop a schema change it was reading.
        guard tasks[.refresh] == nil else {
            queuedRefresh = queuedRefresh == true || schemaChanged
            return
        }
        refreshingSchema = schemaChanged
        let database = watcher ?? self.database
        let selected = summary(for: selection)
        tasks[.refresh] = Task { [weak self] in
            let info = try? await database.info()
            var newSchema: DatabaseSchema?
            var newCoreData: CoreDataStore?
            var selectedDescription: TableDescription?
            if schemaChanged {
                newSchema = try? await database.schema()
                newCoreData = try? await database.coreDataStore()
                if let selected, newSchema?.all.contains(where: { $0.id == selected.id }) == true {
                    selectedDescription = try? await database.describe(selected)
                }
            }
            guard let self, !Task.isCancelled else { return }
            tasks.finish(.refresh)
            lastRefresh = .now
            dataVersion += 1
            if let info { opened.info = info }
            if schemaChanged { coreData = newCoreData }
            if let newSchema, newSchema != schema { adopt(newSchema) }
            if let grid = tableGrid, selection == grid.description.summary.id {
                if schemaChanged, let selectedDescription, selectedDescription.summary.id == grid.description.summary.id,
                    selectedDescription != grid.description
                {
                    reloadSelection(keeping: grid)
                } else if activeQueryID != nil {
                    // Out of sight behind a query; read again when the table is shown.
                    grid.markNeedsReload()
                } else {
                    grid.databaseDidChange()
                }
            }
            if schemaChanged, detailMode == .structure { loadStructure() }
            refreshQueries(schemaChanged: schemaChanged)
            loadBadges(changed: true)
            if let queued = queuedRefresh {
                queuedRefresh = nil
                databaseDidChange(schemaChanged: queued)
            }
        }
    }

    /// Switches to a schema read again: tables that are gone leave the sidebar (and the window
    /// shows another if the selected one went), and names and columns are looked up afresh.
    private func adopt(_ newSchema: DatabaseSchema) {
        schema = newSchema
        describedTables = [:]
        incomingKeys = [:]
        tasks[.paletteColumns] = nil
        paletteItems = []
        if showsCommandPalette { showCommandPalette() }
        tasks[.completions] = nil
        if activeQuery != nil { loadCompletionCatalog() }
        let ids = Set(newSchema.all.map(\.id))
        rowCountBadges = rowCountBadges.filter { ids.contains($0.key) }
        if let selection, !ids.contains(selection) {
            self.selection = newSchema.firstShown(coreData: coreData)?.id
        }
    }

    /// Prepares the selected table again, because its columns or indexes changed, keeping the
    /// grid's sort, filter and focused cell where they still fit.
    private func reloadSelection(keeping grid: GridModel) {
        guard let id = selection else { return }
        let spec = grid.spec
        let focus = grid.focus.map { (row: $0.row, column: Optional(grid.columns[$0.column].name)) }
        pendingSpec = (
            id,
            { description in
                var kept = spec
                kept.table = description.ref
                guard (try? BrowseQuery(description, spec: kept)) != nil else { return nil }
                return (kept, focus)
            },
            false
        )
        loadedSelection = nil
        loadSelection()
    }

    func close() {
        IntentNavigator.shared.unregister(self)
        let savesQueries = tasks[.querySave] != nil
        if tasks[.memory] != nil { rememberWindow() }
        tasks.cancelAll()
        export?.cancel()
        tableGrid?.stop()
        for query in queries { query.close() }
        if savesQueries { saveQueries() }
        movedAccess?.stopAccessingSecurityScopedResource()
        movedAccess = nil
    }
}
