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
    @ObservationIgnored private var badgeTask: Task<Void, Never>?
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
        selectionTask?.cancel()
        structureTask?.cancel()
        badgeTask?.cancel()
        grid?.stop()
    }
}
