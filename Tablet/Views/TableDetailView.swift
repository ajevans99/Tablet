import SQLiteCore
import SwiftUI

struct TableDetailView: View {
    var session: DatabaseSession

    var body: some View {
        // A VStack rather than safeAreaInset: the grid ignores the top safe area so rows scroll
        // under the toolbar glass, which would also slide them under an inset banner.
        VStack(spacing: 0) {
            if let reason = session.opened.fallbackReason {
                SnapshotBanner(reason: reason, mayBeStale: session.opened.hadWALContent)
            }
            content
        }
    }

    /// The grid stays in the hierarchy while Structure is showing, so switching back keeps the
    /// scroll position and loaded pages.
    @ViewBuilder private var content: some View {
        ZStack {
            data
                .opacity(session.detailMode == .data ? 1 : 0)
                .allowsHitTesting(session.detailMode == .data)
                .accessibilityHidden(session.detailMode != .data)
            if session.detailMode == .structure {
                StructureView(session: session)
            }
        }
    }

    private func gridActions(for grid: GridModel) -> GridActions {
        GridActions(
            followForeignKey: { [weak session, weak grid] row, column in
                guard let session, let grid else { return }
                session.followForeignKey(grid: grid, row: row, column: column)
            },
            showInspector: { [weak session] in session?.showsInspector = true },
            copy: { [weak session] format in session?.copy(format) }
        )
    }

    @ViewBuilder private var data: some View {
        Group {
            if let grid = session.grid {
                DataGrid(model: grid, actions: gridActions(for: grid))
                    .ignoresSafeArea(.container, edges: .top)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        StatusBar(session: session, grid: grid)
                    }
            } else if let error = session.selectionError {
                ContentUnavailableView {
                    Label("Couldn’t Load Rows", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Show Structure") { session.detailMode = .structure }
                }
            } else if session.selection == nil {
                ContentUnavailableView("No Table Selected", systemImage: "tablecells", description: Text("Choose a table in the sidebar."))
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// Shown when a WAL database had to be opened `immutable`, which ignores the write-ahead log
/// and changes made by other apps while it is open.
private struct SnapshotBanner: View {
    var reason: String
    var mayBeStale: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: mayBeStale ? "exclamationmark.triangle.fill" : "camera.metering.center.weighted")
                .foregroundStyle(mayBeStale ? AnyShapeStyle(.yellow) : AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 2) {
                Text(mayBeStale ? "Showing a snapshot that may be out of date" : "Showing a read-only snapshot")
                    .font(.callout.weight(.semibold))
                Text(
                    mayBeStale
                        ? "Tablet couldn't open this database's write-ahead log, so recent changes stored there aren't shown."
                        : "Changes other apps make to this database while it's open won't appear until you reopen it."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .help(reason)
    }
}

private struct StatusBar: View {
    var session: DatabaseSession
    var grid: GridModel
    @AppStorage(Preferences.showsPerformanceDetailsKey) private var showsPerformanceDetails = false

    var body: some View {
        HStack(spacing: 14) {
            Text(rowCountText)
                .monospacedDigit()
                .contentTransition(.numericText())
            Text("\(grid.columns.count) columns")
            if let sort = grid.sort {
                Label {
                    Text("Sorted by \(sort.column)")
                } icon: {
                    Image(systemName: sort.ascending ? "arrow.up" : "arrow.down")
                }
                if !grid.isSortCheap(sort.column), !grid.hasSnapshot {
                    Text("not indexed")
                        .foregroundStyle(.orange)
                        .help(
                            "There’s no index on this column, so each page scans the table and sorts it until Tablet has read the whole order in the background. Add an index for fast sorting."
                        )
                }
            }
            if let error = grid.loadError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let job = session.export {
                ExportStatus(job: job)
            }
            progress
            if showsPerformanceDetails, let fetch = grid.lastFetch {
                Text("Page \(fetch.page + 1) in \(fetch.milliseconds, format: .number.precision(.fractionLength(1))) ms")
                    .monospacedDigit()
                    .help("Last page query, positioned by \(fetch.strategy)")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var rowCountText: String {
        guard grid.spec.isFiltered else { return Self.rows(grid.rowCount) }
        let matches =
            switch grid.rowCount {
            case .exact(let count): count == 1 ? "1 match" : "\(count.formatted()) matches"
            case .estimated(let count): "\(count.formatted())+ matches"
            case .unknown: "Searching…"
            }
        guard let total = grid.tableRowCount.value else { return matches }
        let of = grid.tableRowCount.isExact ? total.formatted() : "about \(total.formatted())"
        return "\(matches) of \(of) rows"
    }

    private static func rows(_ count: RowCount) -> String {
        switch count {
        case .exact(let count): count == 1 ? "1 row" : "\(count.formatted()) rows"
        case .estimated(let count): "About \(count.formatted()) rows"
        case .unknown: "Counting rows…"
        }
    }

    @ViewBuilder
    private var progress: some View {
        switch grid.indexing {
        case .running(let scanned, let estimate):
            HStack(spacing: 6) {
                if let estimate, estimate > 0 {
                    ProgressView(value: min(Double(scanned) / Double(estimate), 1))
                        .frame(width: 60)
                } else {
                    ProgressView().controlSize(.mini)
                }
                if grid.isApplyingQuery {
                    Text(grid.spec.isFiltered ? "Filtering" : "Sorting")
                        .help("Reading the matching rows in order in the background. Browsing works meanwhile.")
                    Button("Stop", systemImage: "xmark.circle.fill") { session.cancelQuery() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Stop, and go back to the previous rows (⌘.)")
                        .keyboardShortcut(".", modifiers: .command)
                } else {
                    Text("Indexing pages")
                        .help("Reading the table in the background so any row can be reached directly. Browsing works meanwhile.")
                }
            }
        case .failed(let message):
            Label("Indexing failed", systemImage: "exclamationmark.triangle")
                .help(message)
        case .idle, .done:
            EmptyView()
        }
    }
}

/// An export's progress, then its result, in the status bar.
private struct ExportStatus: View {
    var job: ExportJob

    var body: some View {
        HStack(spacing: 6) {
            switch job.state {
            case .running:
                if let expected = job.expectedRows, expected > 0 {
                    ProgressView(value: min(Double(job.rowsWritten) / Double(expected), 1))
                        .frame(width: 60)
                    Text("Exporting \(job.rowsWritten.formatted()) of \(expected.formatted()) rows")
                        .monospacedDigit()
                        .help("Writing \(job.url.lastPathComponent). Browsing works meanwhile.")
                } else {
                    ProgressView().controlSize(.mini)
                    Text("Exporting \(job.rowsWritten.formatted()) rows")
                        .monospacedDigit()
                        .help("Writing \(job.url.lastPathComponent). Browsing works meanwhile.")
                }
                Button("Stop Export", systemImage: "xmark.circle.fill") { job.cancel() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Stop exporting, and remove the partial file")
            case .finished(let rows):
                Label(
                    rows == 1 ? "Exported 1 row" : "Exported \(rows.formatted()) rows",
                    systemImage: "checkmark.circle"
                )
                .help(job.url.path(percentEncoded: false))
                Button("Show in Finder") { job.showInFinder() }
                    .buttonStyle(.link)
            }
        }
    }
}
