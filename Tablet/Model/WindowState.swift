import SQLiteCore

/// What a window shows, saved with the window so it comes back the same when macOS restores it:
/// the table, its sort and filter, the focused cell, and which panes are open.
struct WindowState: Codable, Equatable {
    var table: String?
    /// `nil` when the table is unsorted and unfiltered.
    var spec: QuerySpec?
    var focusRow: Int?
    var focusColumn: String?
    var detailMode = DetailMode.data
    var showsInspector = false
}

extension DatabaseSession {
    var windowState: WindowState {
        var state = WindowState(table: selectedTableName, detailMode: detailMode, showsInspector: showsInspector)
        if let grid {
            if grid.spec != QuerySpec(table: grid.description.ref) { state.spec = grid.spec }
            if let focus = grid.focus {
                state.focusRow = focus.row
                state.focusColumn = grid.columns[focus.column].name
            }
        }
        return state
    }

    /// Shows what a restored window showed before. A saved sort or filter that no longer fits
    /// the table (a column was dropped or renamed) is ignored rather than shown as an error.
    func restore(_ state: WindowState) {
        // An explicit table on the command line (the performance harness) wins.
        guard LaunchOptions.initialTable == nil else { return }
        detailMode = state.detailMode
        showsInspector = state.showsInspector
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
}
