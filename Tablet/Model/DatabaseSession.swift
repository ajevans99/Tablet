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
            if selection != oldValue { loadSelection() }
        }
    }

    var detailMode = DetailMode.data
    var showsInspector = false
    var showsCommandPalette = false
    /// Tables, views and (once loaded) their columns, for the command palette.
    private(set) var paletteItems: [PaletteItem] = []
    private(set) var grid: GridModel?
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
    /// Where foreign-key jumps came from, for Back.
    private(set) var backStack: [BackEntry] = []

    struct BackEntry {
        var id: TableSummary.ID
        var spec: QuerySpec
        /// The focused row and column, selected again on return.
        var focus: (row: Int, column: String)?
    }
    /// A sort and filter for a table that's still loading, applied when its grid is installed.
    @ObservationIgnored private var pendingSpec: (id: TableSummary.ID, make: (TableDescription) -> Destination?)?
    @ObservationIgnored private var badgeTask: Task<Void, Never>?
    @ObservationIgnored private var paletteColumnsTask: Task<Void, Never>?
    @ObservationIgnored var copyTask: Task<Void, Never>?
    /// The export in progress, or the last one for a few seconds after it finishes.
    var export: ExportJob?
    /// Long scans (anchors, counts) run here so they never block page fetches.
    @ObservationIgnored private let backgroundDatabase: SQLiteDatabase?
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
        let preferred = reselect ?? LaunchOptions.initialTable
        let initial = opened.schema.all.first { $0.name == preferred } ?? opened.schema.tables.first ?? opened.schema.views.first
        self.selection = initial?.id
        filterBar.onApply = { [weak self] in self?.detailMode = .data }
        loadSelection()
        loadBadges()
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
        grid?.stop()
        guard let prepared else {
            grid = nil
            selectedDescription = nil
            filterBar.attach(nil)
            return
        }
        let model = GridModel(prepared: prepared, database: database, backgroundDatabase: backgroundDatabase, session: self)
        if !reportedFirstRows {
            reportedFirstRows = true
            let table = prepared.description.ref.name
            model.onFirstRows = { [weak self] stages in self?.reportFirstRows(table: table, stages: stages) }
        }
        selectedDescription = prepared.description
        grid = model
        filterBar.attach(model)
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
            filterBar.attach(model)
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
            if selection == item.tableID, let grid {
                grid.requestSelection(row: grid.focus?.row ?? 0, column: item.name)
                return
            }
            remember()
            show(item.tableID) { description in (QuerySpec(table: description.ref), (row: 0, column: item.name)) }
        } else if selection != item.tableID {
            remember()
            selection = item.tableID
        }
    }

    /// Adds where the window is now to the Back stack.
    private func remember() {
        guard let grid, let selection else { return }
        let focus = grid.focus.map { (row: $0.row, column: grid.columns[$0.column].name) }
        backStack.append(BackEntry(id: selection, spec: grid.spec, focus: focus))
    }

    // MARK: Foreign keys

    /// Opens the row that a foreign-key cell refers to: the referenced table, filtered to the
    /// key's values. Back (⌘[) returns.
    func followForeignKey(grid: GridModel, row: Int, column: Int) {
        let name = grid.columns[column].name
        guard let fk = grid.description.foreignKeys.first(where: { $0.originColumns.contains(name) }),
            let destination = summary(named: fk.destinationTable),
            let locator = grid.locator(forRow: row)
        else {
            NSSound.beep()
            return
        }
        let indexes = fk.originColumns.compactMap { origin in grid.columns.firstIndex { $0.name == origin } }
        guard indexes.count == fk.originColumns.count else { return NSSound.beep() }
        let database = self.database
        let query = grid.query
        Task {
            guard let cells = try? await database.fetchRow(query, at: locator) else { return NSSound.beep() }
            let values = indexes.map { cells[$0].isTruncated ? nil : cells[$0].value.filterText }
            guard values.allSatisfy({ $0 != nil }) else { return NSSound.beep() }
            open(destination, columns: fk.destinationColumns, values: values.compactMap(\.self))
        }
    }

    /// Shows `destination` filtered to rows whose `columns` (`nil` meaning its primary key)
    /// equal `values`.
    private func open(_ destination: TableSummary, columns: [String?], values: [String]) {
        remember()
        let make: (TableDescription) -> QuerySpec? = { description in
            let primaryKey = description.columns.filter { $0.primaryKeyPosition > 0 }
                .sorted { $0.primaryKeyPosition < $1.primaryKeyPosition }.map(\.name)
            var keys = primaryKey.makeIterator()
            let resolved = columns.compactMap { $0 ?? keys.next() }
            guard resolved.count == values.count else { return nil }
            var spec = QuerySpec(table: description.ref)
            spec.filters = zip(resolved, values).map { Filter(column: $0, .equals, $1) }
            return spec
        }
        detailMode = .data
        show(destination.id) { description in
            make(description).map { spec in (spec, (row: 0, column: spec.filters.first?.column)) }
        }
    }

    func goBack() {
        guard let last = backStack.popLast() else { return }
        detailMode = .data
        show(last.id) { _ in (last.spec, last.focus.map { (row: $0.row, column: Optional($0.column)) }) }
    }

    /// What to show after a jump: a sort and filter, and the row to select once it loads.
    typealias Destination = (spec: QuerySpec, selection: (row: Int, column: String?)?)

    func show(_ id: TableSummary.ID, make: @escaping (TableDescription) -> Destination?) {
        if selection == id, let grid {
            if let destination = make(grid.description) {
                apply(destination, to: grid)
            }
        } else {
            pendingSpec = (id, make)
            selection = id
        }
    }

    private func apply(_ destination: Destination, to grid: GridModel) {
        grid.apply(destination.spec)
        filterBar.attach(grid)
        if let selection = destination.selection {
            grid.requestSelection(row: selection.row, column: selection.column)
        }
    }

    /// Stops a sort or filter that's still running and goes back to the last finished one.
    func cancelQuery() {
        guard let grid else { return }
        grid.cancelQuery()
        filterBar.attach(grid)
    }

    /// Called when a grid learns the exact count of its table.
    func noteRowCount(_ count: RowCount, for id: TableSummary.ID) {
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
        grid?.stop()
    }
}
