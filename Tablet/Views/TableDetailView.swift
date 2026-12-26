import SQLiteCore
import SwiftUI
import UniformTypeIdentifiers

struct TableDetailView: View {
    var session: DatabaseSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // A VStack rather than safeAreaInset: the grid ignores the top safe area so rows scroll
        // under the toolbar glass, which would also slide them under an inset banner.
        VStack(spacing: 0) {
            if let reason = session.opened.fallbackReason {
                SnapshotBanner(session: session, reason: reason, mayBeStale: session.opened.hadWALContent)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
            content
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.3), value: session.opened.fallbackReason)
    }

    /// The grid stays in the hierarchy while Structure or Diagram is showing, so switching back
    /// keeps the scroll position and loaded pages.
    @ViewBuilder private var content: some View {
        ZStack {
            data
                .opacity(session.detailMode == .data ? 1 : 0)
                .allowsHitTesting(session.detailMode == .data)
                .accessibilityHidden(session.detailMode != .data)
            switch session.detailMode {
            case .data: EmptyView()
            case .structure: StructureView(session: session)
            case .diagram: DiagramView(session: session)
            }
        }
        // A crossfade, which isn't motion, so it stays under Reduce Motion.
        .animation(.easeInOut(duration: 0.15), value: session.detailMode)
        .modifier(NoticeOverlay(session: session))
    }

    @ViewBuilder private var data: some View {
        Group {
            if let grid = session.tableGrid {
                DataGrid(model: grid, actions: session.gridActions(for: grid))
                    .ignoresSafeArea(.container, edges: .top)
                    .overlay {
                        if let arrival = session.arrival(for: grid) {
                            if !arrival.isReferrers, grid.rowCount == .exact(0) {
                                MissingReferenceView(arrival: arrival) { session.goBack() }
                            }
                        } else {
                            NoMatchesOverlay(session: session, grid: grid)
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        StatusBar(session: session, grid: grid)
                    }
            } else if let error = session.selectionError {
                ContentUnavailableView {
                    Label("Couldn’t Load Rows", systemImage: "exclamationmark.triangle")
                        .symbolEffectOnAppear(.wiggle)
                } description: {
                    Text(error)
                } actions: {
                    Button("Show Structure") { session.detailMode = .structure }
                }
            } else if session.selection == nil {
                ContentUnavailableView("No Table Selected", systemImage: "tablecells", description: Text("Select a table in the sidebar."))
            } else {
                DelayedProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

extension DatabaseSession {
    func gridActions(for grid: GridModel) -> GridActions {
        GridActions(
            followForeignKey: { [weak self, weak grid] row, column, key in
                guard let self, let grid else { return }
                followForeignKey(grid: grid, row: row, column: column, key: key)
            },
            showInspector: { [weak self] in self?.showsInspector = true },
            copy: { [weak self] format in self?.copy(format) },
            findRows: { [weak self] in self?.focusFilter() }
        )
    }
}

/// The session's notice, over the bottom of the rows. Except on the Mac, its export is there too.
struct NoticeOverlay: ViewModifier {
    var session: DatabaseSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    if let notice = session.notice {
                        NoticeView(notice: notice) { session.dismissNotice(notice.id) }
                            // Each notice is a view of its own, so a newer one replaces it with a
                            // transition and gets its full time on screen.
                            .id(notice.id)
                            .padding(.horizontal, 16)
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .bottom)))
                    }
                    #if !os(macOS)
                    if let job = session.export {
                        ExportCard(job: job) { session.export = nil }
                            .id(ObjectIdentifier(job))
                            .padding(.horizontal, 12)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                    #endif
                }
                // Above the status bar.
                .padding(.bottom, StatusBar.height + 12)
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.25), value: session.notice)
            #if !os(macOS)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.3), value: session.export.map(ObjectIdentifier.init))
            #endif
    }
}

/// Why something couldn't be done, such as following a foreign key that's NULL, or that a copy
/// worked. Goes away by itself after a few seconds, but not while the pointer is over it.
private struct NoticeView: View {
    var notice: DatabaseSession.Notice
    var dismiss: () -> Void
    @State private var isHovered = false

    private var isConfirmation: Bool { notice.kind == .confirmation }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: isConfirmation ? "checkmark.circle.fill" : "info.circle.fill")
                .foregroundStyle(isConfirmation ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                .symbolEffectOnAppear(.bounce)
                .accessibilityHidden(true)
            Text(notice.message)
                .fixedSize(horizontal: false, vertical: true)
            Button("Dismiss", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: 460)
        .panelGlass(in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .onHover { isHovered = $0 }
        .task(id: isHovered) {
            guard !isHovered else { return }
            // A confirmation needs only a glance; a problem may need reading.
            guard (try? await Task.sleep(for: isConfirmation ? .seconds(2) : .seconds(6))) != nil else { return }
            dismiss()
        }
    }
}

/// Over rows a filter left none of: says so, with a button that clears the filter.
struct NoMatchesOverlay: View {
    var session: DatabaseSession
    var grid: GridModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isEmpty: Bool { !grid.spec.filters.isEmpty && grid.rowCount == .exact(0) }

    var body: some View {
        ZStack {
            if isEmpty {
                ContentUnavailableView {
                    Label("No Matching Rows", systemImage: "line.3.horizontal.decrease.circle")
                        .symbolEffectOnAppear(.bounce)
                } description: {
                    Text("No rows match \(filterDescription).")
                } actions: {
                    Button(grid.spec.filters.count == 1 ? "Clear Filter" : "Clear Filters") { session.filterBar.clear() }
                }
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
                .panelGlass(in: .rect(cornerRadius: 18))
                .padding(24)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(.snappy(duration: 0.25), value: isEmpty)
    }

    private var filterDescription: String {
        grid.spec.filters.map { $0.displayText(titles: session.filterBar.titles) }.formatted(.list(type: .and))
    }
}

/// A followed foreign key whose row isn't there: the referenced table has no row with its values.
private struct MissingReferenceView: View {
    var arrival: DatabaseSession.Arrival
    var goBack: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No Row in \(arrival.destination)", systemImage: "questionmark.circle")
        } description: {
            Text(
                "\(arrival.origin) refers to the row where \(arrival.filters.map(\.displayText).formatted(.list(type: .and))), but \(arrival.destination) doesn’t have that row. It may have been deleted while foreign key enforcement was off."
            )
        } actions: {
            Button("Go Back", action: goBack)
        }
        .frame(maxWidth: 420)
        .fixedSize(horizontal: false, vertical: true)
        .panelGlass(in: .rect(cornerRadius: 18))
        .padding(24)
    }
}

/// Shown when a WAL database had to be opened `immutable`, which ignores the write-ahead log
/// and changes made by other apps while it is open.
private struct SnapshotBanner: View {
    var session: DatabaseSession
    var reason: String
    var mayBeStale: Bool
    #if !os(macOS)
    @State private var isChoosingFolder = false
    #endif

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: mayBeStale ? "exclamationmark.triangle.fill" : "camera.metering.center.weighted")
                .foregroundStyle(mayBeStale ? AnyShapeStyle(.yellow) : AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 2) {
                Text(mayBeStale ? "Showing a snapshot that may be out of date" : "Showing a read-only snapshot")
                    .font(.callout.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #if !os(macOS)
                if offersFolderAccess {
                    Button("Allow Folder Access…") { isChoosingFolder = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .padding(.top, 4)
                }
                #endif
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .help(reason)
        #if !os(macOS)
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            grant(folder)
        }
        .fileDialogDefaultDirectory(session.database.url.deletingLastPathComponent())
        .fileDialogMessage("Choose the folder that contains “\(session.database.url.lastPathComponent)”.")
        .fileDialogConfirmationLabel("Allow")
        #endif
    }

    private var detail: String {
        #if os(macOS)
        mayBeStale
            ? String(localized: "Tablet couldn’t open this database’s write-ahead log, so recent changes may be missing.")
            : String(localized: "Changes other apps make won’t appear until you reopen the database.")
        #else
        offersFolderAccess
            ? String(localized: "To see recent changes, allow Tablet to read the folder that contains this database.")
            : String(localized: "Tablet couldn’t open this database’s write-ahead log, so recent changes may be missing.")
        #endif
    }

    #if !os(macOS)
    private var offersFolderAccess: Bool { !FolderAccess.shared.covers(session.database.url) }

    private func grant(_ folder: URL) {
        let database = session.database.url
        guard FolderAccess.folder(folder, contains: database) else {
            session.presentAlert(
                String(localized: "Choose the Database’s Folder"),
                message: String(localized: "“\(folder.lastPathComponent)” doesn’t contain “\(database.lastPathComponent)”.")
            )
            return
        }
        do {
            try FolderAccess.shared.grant(folder)
        } catch {
            session.presentAlert(String(localized: "Couldn’t Allow Access to the Folder"), message: error.localizedDescription)
            return
        }
        Task { await session.reopenFromFile() }
    }
    #endif
}

/// "Updated" for a few seconds after the database changed under the window and its rows were
/// read again. Its arrow turns once for each change.
private struct RefreshStatus: View {
    var date: Date?
    @State private var isShowing = false
    @State private var turns = 0

    var body: some View {
        ZStack {
            if isShowing, let date {
                Label("Updated", systemImage: "arrow.clockwise")
                    .symbolEffect(.rotate, value: turns)
                    .help("Another app changed this database at \(date.formatted(date: .omitted, time: .standard)). Tablet reloaded it.")
                    .transition(.opacity)
            }
        }
        .task(id: date) {
            guard date != nil else { return }
            withAnimation(.easeOut(duration: 0.15)) { isShowing = true }
            // Once the label is on screen, so a label that's just appearing turns too.
            guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
            turns += 1
            // A newer change restarts the task; leave the label showing for it.
            guard (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            withAnimation(.easeIn(duration: 0.6)) { isShowing = false }
        }
    }
}

struct StatusBar: View {
    var session: DatabaseSession
    var grid: GridModel
    /// Shown before the row count, such as how long a query took.
    var leading: String?
    /// Floats over a sheet's rows, whose bar already has the counts, rather than filling the bottom edge.
    var isFloating = false
    @AppStorage(Preferences.showsPerformanceDetailsKey) private var showsPerformanceDetails = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    #if os(macOS)
    static let height: CGFloat = 26
    #else
    /// Taller than on the Mac, for a button that's tapped rather than clicked.
    static let height: CGFloat = 36
    #endif

    /// Whether what's going on needs the room of the details that are always there, as on iPhone.
    private var omitsDetails: Bool {
        #if os(macOS)
        false
        #else
        sizeClass == .compact
            && (session.arrival(for: grid) != nil || grid.sort != nil || grid.loadError != nil || isShowingProgress)
        #endif
    }

    /// Whether there's more to say than the counts, for a place that shows those elsewhere.
    static func hasActivity(session: DatabaseSession, grid: GridModel) -> Bool {
        switch grid.indexing {
        case .running, .failed: return true
        case .idle, .done: break
        }
        return grid.sort != nil || grid.loadError != nil || session.arrival(for: grid) != nil
            || UserDefaults.standard.bool(forKey: Preferences.showsPerformanceDetailsKey)
    }

    var body: some View {
        HStack(spacing: 14) {
            if let leading {
                Text(leading).monospacedDigit()
            }
            if !isFloating {
                Text(Self.rowCountText(for: grid))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .layoutPriority(1)
                if !omitsDetails {
                    Text(Self.columnCountText(for: grid))
                }
            }
            if let arrival = session.arrival(for: grid) {
                Button {
                    session.goBack()
                } label: {
                    Label("From \(arrival.origin)", systemImage: "arrow.uturn.backward")
                        #if os(macOS)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: .capsule)
                        #else
                    .labelIconToTitleSpacing(5)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.quaternary, in: .capsule)
                    .frame(height: Self.height)
                    .contentShape(.rect)
                        #endif
                }
                .buttonStyle(.plain)
                .help(
                    arrival.isReferrers
                        ? "Showing the rows in \(arrival.destination) that refer to \(arrival.origin). Click to go back (⌘[)."
                        : "Showing the row in \(arrival.destination) that \(arrival.origin) refers to. Click to go back (⌘[)."
                )
                .transition(appearing)
            }
            if let sort = grid.sort {
                Label {
                    Text("Sorted by \(sort.column)")
                } icon: {
                    Image(systemName: sort.ascending ? "arrow.up" : "arrow.down")
                        .contentTransition(.symbolEffect(.replace))
                }
                .transition(appearing)
                if !grid.isSortCheap(sort.column), !grid.hasSnapshot {
                    Text("not indexed")
                        .foregroundStyle(.orange)
                        .help(
                            "This column has no index, so each page scans and sorts the table until Tablet finishes reading the order in the background. Add an index for faster sorting."
                        )
                        .transition(appearing)
                }
            }
            if let error = grid.loadError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .transition(appearing)
            }
            if !isFloating {
                Spacer(minLength: 8)
            }
            RefreshStatus(date: session.lastRefresh)
            #if os(macOS)
            if let job = session.export {
                ExportStatus(job: job)
                    .transition(appearing)
            }
            #endif
            progress
            if showsPerformanceDetails, !omitsDetails, let fetch = grid.lastFetch {
                Text("Page \(fetch.page + 1) in \(fetch.milliseconds, format: .number.precision(.fractionLength(1))) ms")
                    .monospacedDigit()
                    .help("Last page query, positioned by \(fetch.strategy)")
            }
        }
        #if os(macOS)
        .font(.caption)
        #else
        .font(.footnote)
        #endif
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .modifier(StatusBarBackground(isFloating: isFloating))
        .animation(changeAnimation, value: Self.rowCountText(for: grid))
        .animation(changeAnimation, value: grid.sort)
        .animation(changeAnimation, value: session.arrival(for: grid))
        .animation(changeAnimation, value: grid.loadError)
        .animation(changeAnimation, value: session.export?.state)
        .animation(changeAnimation, value: isShowingProgress)
    }

    /// How a change in the bar animates: the row count rolls, and items fade in and out.
    private var changeAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.3)
    }

    /// How an item comes and goes, making room for itself rather than pushing in.
    private var appearing: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9))
    }

    /// Whether ``progress`` shows anything; its own changes, such as how far a scan has got, don't
    /// animate.
    private var isShowingProgress: Bool {
        switch grid.indexing {
        case .running, .failed: true
        case .idle, .done: false
        }
    }

    static func columnCountText(for grid: GridModel) -> String {
        grid.columns.count == 1 ? "1 column" : "\(grid.columns.count) columns"
    }

    static func rowCountText(for grid: GridModel) -> String {
        guard grid.spec.isFiltered else { return rows(grid.rowCount) }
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
                        .help("Reading matching rows in the background. You can keep browsing.")
                    Button("Stop", systemImage: "xmark.circle.fill") { session.cancelQuery() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Stop and return to the previous rows (⌘.)")
                } else if grid.query.rowKey == .none {
                    Text("Counting rows")
                        .help("Counting rows in the background. You can keep browsing.")
                } else {
                    Text("Indexing pages")
                        .help("Reading the table in the background so you can jump to any row. You can keep browsing.")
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

private struct StatusBarBackground: ViewModifier {
    var isFloating: Bool

    func body(content: Content) -> some View {
        if isFloating {
            content
                .padding(.horizontal, 14)
                .frame(height: 34)
                .panelGlass(in: .capsule)
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
        } else {
            content
                .padding(.horizontal, 12)
                .frame(height: StatusBar.height)
                .background(.bar)
                .overlay(alignment: .top) { Divider() }
        }
    }
}

#if os(macOS)
/// An export's progress, then its result, in the status bar. Elsewhere it's in an `ExportCard`.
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
                        .help("Writing “\(job.url.lastPathComponent)”. You can keep browsing.")
                } else {
                    ProgressView().controlSize(.mini)
                    Text("Exporting \(job.rowsWritten.formatted()) rows")
                        .monospacedDigit()
                        .help("Writing “\(job.url.lastPathComponent)”. You can keep browsing.")
                }
                Button("Stop Export", systemImage: "xmark.circle.fill") { job.cancel() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Stop exporting and delete the partial file")
            case .finished(let rows):
                Label(
                    rows == 1 ? "Exported 1 row" : "Exported \(rows.formatted()) rows",
                    systemImage: "checkmark.circle"
                )
                .symbolEffectOnAppear(.bounce)
                .help(job.url.path(percentEncoded: false))
                Button("Show in Finder") { job.showInFinder() }
                    .buttonStyle(.link)
            }
        }
    }
}
#endif
