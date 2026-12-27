import Foundation
import SQLiteCore

/// What a window shows, kept in the database's record so it opens the way it was left: the table, its sort and filter, the focused cell, the query showing, and which panes are open.
struct WindowState: Codable, Equatable {
    var table: String?
    /// The query showing in place of the table, if any. Its rows aren't saved: it runs again
    /// when asked.
    var query: UUID?
    /// `nil` when the table is unsorted and unfiltered.
    var spec: QuerySpec?
    var focusRow: Int?
    var focusColumn: String?
    var detailMode = DetailMode.data
    var showsInspector = false
    /// `nil` in state saved before the pane was part of it.
    var inspectorPane: InspectorPane?
    /// `nil` in state saved before the sidebar was part of it.
    var showsSidebar: Bool?
}

extension DatabaseSession {
    var windowState: WindowState {
        var state = WindowState(
            table: selectedTableName, query: activeQueryID, detailMode: detailMode, showsInspector: savedInspector ?? showsInspector,
            inspectorPane: inspectorPane, showsSidebar: showsSidebar)
        if let grid = tableGrid {
            if grid.spec != QuerySpec(table: grid.description.ref) { state.spec = grid.spec }
            if let focus = grid.focus {
                state.focusRow = focus.row
                state.focusColumn = grid.columns[focus.column].name
            }
        }
        return state
    }

    /// Shows what the window showed the last time. A saved sort or filter that no longer fits
    /// the table (a column was dropped or renamed) is ignored rather than shown as an error.
    func restore(_ state: WindowState) {
        showsSidebar = state.showsSidebar ?? true
        // An explicit table on the command line (the performance harness) wins.
        guard LaunchOptions.initialTable == nil else { return }
        detailMode = state.detailMode
        savedInspector = state.showsInspector
        if let pane = state.inspectorPane { inspectorPane = pane }
        defer {
            if let id = state.query, queries.contains(where: { $0.id == id }) { showQuery(id) }
        }
        guard let name = state.table, let summary = summary(named: name) else { return }
        let focus = state.focusRow.map { (row: $0, column: state.focusColumn) }
        show(summary.id) { description in
            var spec = QuerySpec(table: description.ref)
            if let saved = state.spec, saved.table == description.ref, (try? BrowseQuery(description, spec: saved)) != nil {
                spec = saved
            }
            return (spec, focus)
        }
    }

    /// Shows the inspector again beside the rows. Where it would cover them, it stays away, and is
    /// remembered for a wider window.
    func restoreInspector(fits: Bool) {
        guard let saved = savedInspector, fits else { return }
        savedInspector = nil
        if saved { showsInspector = true }
    }

    /// Records what the window shows once it stops changing, for the next time it's opened.
    func rememberWindowSoon() {
        tasks[.memory] = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            self?.rememberWindow()
        }
    }

    func rememberWindow() {
        tasks[.memory] = nil
        // What's on screen isn't what was asked for yet. It changes again once it is.
        guard !hasPendingDestination, let window = try? JSONEncoder().encode(windowState) else { return }
        DatabaseMemory.update(recordID) { $0.window = window }
    }
}
