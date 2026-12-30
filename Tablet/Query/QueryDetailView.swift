import SQLiteCore
import SwiftUI

/// A query: its SQL, and the rows it returned in the same grid tables use. The rows are below the
/// SQL, or on iPhone in a sheet over it.
struct QueryDetailView: View {
    var session: DatabaseSession
    var query: QueryEditor
    /// Whether the rows are in a sheet over the SQL, as on iPhone held upright.
    var showsResultsInSheet = false

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            QueryAssistantPanel(session: session, query: query)
            VSplitView {
                editor
                    .frame(minHeight: 64, idealHeight: 170, maxHeight: .infinity)
                resultsPane
                    .frame(minHeight: 160, maxHeight: .infinity)
                    .layoutPriority(1)
            }
        }
        .modifier(NoticeOverlay(session: session))
        #else
        if showsResultsInSheet {
            QuerySheetLayout(session: session, query: query)
        } else {
            VStack(spacing: 0) {
                QueryAssistantPanel(session: session, query: query)
                EditorSplit {
                    editor
                } results: {
                    QueryResults(session: session, query: query)
                }
            }
            .modifier(NoticeOverlay(session: session))
        }
        #endif
    }

    private var editor: some View {
        SQLEditorView(editor: query) { [weak session] in session?.completionCatalog }
            .modifier(DiagnosticOverlay(query: query))
    }

    #if os(macOS)
    private var resultsPane: some View {
        VStack(spacing: 0) {
            QueryBar(session: session, query: query)
            QueryResults(session: session, query: query)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    #endif
}

/// A query's rows, or what there is instead: progress, an error, or how to run it.
struct QueryResults: View {
    var session: DatabaseSession
    var query: QueryEditor
    /// In a sheet, whose bar already has the counts and the timing.
    var isInSheet = false

    var body: some View {
        if let result = query.result {
            VStack(spacing: 0) {
                if case .failed(let message) = query.status {
                    QueryMessage(message: message, isError: true, query: query)
                }
                if result.prepared.isTruncated {
                    QueryMessage(
                        message:
                            "Showing the first \(SQLiteDatabase.querySnapshotLimit.formatted()) rows. Tablet can’t page this statement, so it keeps only that many.",
                        isError: false
                    )
                }
                rows(result)
                    .opacity(query.isRunning ? 0.4 : 1)
                    // Dims only once a run has taken long enough to notice, and brightens at once.
                    .animation(
                        query.isRunning ? .easeIn(duration: 0.2).delay(RunningView.delay) : .easeOut(duration: 0.15),
                        value: query.isRunning
                    )
                    .overlay {
                        if query.isRunning { RunningView(session: session) }
                    }
            }
        } else if query.isRunning {
            RunningView(session: session)
        } else if case .failed(let message) = query.status, isInSheet {
            // The sheet's title says it couldn't run.
            ScrollView {
                VStack(spacing: 14) {
                    Text(message)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                    FixButton(query: query, diagnostic: query.failure)
                        .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .padding()
            }
            .scrollBounceBehavior(.basedOnSize)
        } else if case .failed(let message) = query.status {
            ContentUnavailableView {
                Label("Couldn’t Run the Query", systemImage: "exclamationmark.triangle")
                    .symbolEffectOnAppear(.wiggle)
            } description: {
                Text(message)
                    .textSelection(.enabled)
            } actions: {
                FixButton(query: query, diagnostic: query.failure)
            }
        } else {
            ContentUnavailableView {
                Label("Run a Query", systemImage: "play")
            } description: {
                #if os(macOS)
                Text(
                    "Type SQL above and press Command-Return to run the selected text or the statement at the insertion point. Press Esc to complete table and column names. Tablet opens databases read-only, so queries can’t change anything."
                )
                #else
                Text(
                    "Type SQL above and tap Run in the toolbar to run the selected text or the statement at the insertion point. Matching table and column names appear as you type. Tablet opens databases read-only, so queries can’t change anything."
                )
                #endif
            }
        }
    }

    @ViewBuilder private func rows(_ result: QueryEditor.Result) -> some View {
        let grid = DataGrid(model: result.grid, actions: session.gridActions(for: result.grid))
            .overlay { EmptyRowsOverlay(session: session, grid: result.grid) }
        #if !os(macOS)
        if isInSheet {
            let hasStatus = StatusBar.hasActivity(session: session, grid: result.grid)
            // The rows go to the sheet's edge, and scroll clear of its corners and the status.
            grid
                .environment(\.gridBottomMargin, hasStatus ? 66 : 28)
                .overlay(alignment: .bottom) {
                    if hasStatus { StatusBar(session: session, grid: result.grid, isFloating: true) }
                }
                .ignoresSafeArea(.container, edges: .bottom)
        } else {
            grid.safeAreaInset(edge: .bottom, spacing: 0) { statusBar(result) }
        }
        #else
        grid.safeAreaInset(edge: .bottom, spacing: 0) { statusBar(result) }
        #endif
    }

    private func statusBar(_ result: QueryEditor.Result) -> some View {
        StatusBar(session: session, grid: result.grid, leading: Self.timing(result.elapsed))
    }

    static func timing(_ elapsed: Duration) -> String {
        let milliseconds = elapsed / .milliseconds(1)
        return milliseconds < 1_000
            ? "\(milliseconds.formatted(.number.precision(.fractionLength(0)))) ms"
            : "\((milliseconds / 1_000).formatted(.number.precision(.fractionLength(2)))) s"
    }
}

#if os(macOS)
/// Run, Stop and History, between the SQL and its rows. On other platforms they're in the toolbar.
private struct QueryBar: View {
    var session: DatabaseSession
    var query: QueryEditor

    var body: some View {
        HStack(spacing: 8) {
            RunButton(session: session, query: query)
                .buttonStyle(.borderedProminent)
                .tint(query.isRunning ? Color.secondary : nil)
            Spacer()
            IntelligenceMenu(session: session, query: query)
                .menuIndicator(.hidden)
                .labelStyle(.iconOnly)
                .fixedSize()
            HistoryMenu(session: session, query: query)
                .menuIndicator(.hidden)
                .fixedSize()
        }
        .labelStyle(.titleAndIcon)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}
#endif

/// Run, or Stop while the query runs: one button that turns from one into the other, so it
/// doesn't jump or flash.
struct RunButton: View {
    var session: DatabaseSession
    var query: QueryEditor

    var body: some View {
        Button {
            if query.isRunning { session.stop() } else { runButtonTapped() }
        } label: {
            Label(query.isRunning ? String(localized: "Stop") : String(localized: "Run"), systemImage: query.isRunning ? "stop.fill" : "play.fill")
                .contentTransition(.symbolEffect(.replace))
                #if os(macOS)
            .frame(minWidth: 48)
                #endif
        }
        .help(
            query.isRunning
                ? String(localized: "Stop the query (⌘.)") : String(localized: "Run the selected text or the statement at the insertion point (⌘Return)")
        )
        .animation(.snappy(duration: 0.2), value: query.isRunning)
    }

    private func runButtonTapped() {
        session.runQuery()
        #if !os(macOS)
        Platform.dismissKeyboard()
        #endif
    }
}

/// The statements run in this database, to put back in the editor.
struct HistoryMenu: View {
    var session: DatabaseSession
    var query: QueryEditor

    var body: some View {
        Menu {
            if session.queryHistory.isEmpty {
                Text("No History")
            } else {
                Section("Recent Statements") {
                    ForEach(session.queryHistory.prefix(30)) { entry in
                        Button(Self.title(of: entry)) { query.replaceText(with: entry.sql) }
                    }
                }
                Divider()
                Button("Clear History") { session.clearHistory() }
            }
        } label: {
            Label("History", systemImage: "clock.arrow.circlepath")
        }
        .help("Statements you’ve run in this database")
    }

    private static func title(of entry: QueryHistoryEntry) -> String {
        let line = entry.sql.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        let short = line.count > 70 ? String(line.prefix(70)) + "…" : line
        return "\(short) — \(entry.date.formatted(.relative(presentation: .named)))"
    }
}

/// Shows only once a query has run long enough to notice, so a quick one doesn't flash it.
private struct RunningView: View {
    static let delay = 0.25
    var session: DatabaseSession
    @State private var isShowing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("Running…")
                .foregroundStyle(.secondary)
            Button("Stop") { session.stop() }
        }
        .padding(20)
        .panelGlass(in: .rect(cornerRadius: 16))
        .opacity(isShowing ? 1 : 0)
        .scaleEffect(isShowing || reduceMotion ? 1 : 0.95)
        .task {
            guard (try? await Task.sleep(for: .seconds(Self.delay))) != nil else { return }
            withAnimation(.snappy(duration: 0.25)) { isShowing = true }
        }
    }
}

/// A line above the rows: why the last run failed, or a note about the rows shown.
private struct QueryMessage: View {
    var message: String
    var isError: Bool
    /// The query it's about, to offer a fix.
    var query: QueryEditor?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundStyle(isError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            Text(message)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let query {
                FixButton(query: query, diagnostic: query.failure)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

#if !os(macOS)
/// The editor above the results on iPad and Apple Vision Pro, with a divider to drag between them.
/// Beside them on an iPhone on its side, which has little height to share.
private struct EditorSplit<Editor: View, Results: View>: View {
    @ViewBuilder var editor: Editor
    @ViewBuilder var results: Results
    @AppStorage("QueryEditorHeight") private var height = 200.0
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// The height when the drag began, while there's one.
    @GestureState private var dragStart: Double?

    var body: some View {
        GeometryReader { geometry in
            let isSideBySide = verticalSizeClass == .compact
            let limits = 88...max(Double(geometry.size.height) - 200, 88)
            let layout = isSideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                editor
                    .frame(
                        width: isSideBySide ? geometry.size.width * 0.42 : nil,
                        height: isSideBySide ? nil : height.clamped(to: limits))
                if isSideBySide {
                    Divider()
                } else {
                    divider(limits: limits)
                }
                results
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(.systemBackground))
    }

    private func divider(limits: ClosedRange<Double>) -> some View {
        Capsule()
            .fill(.tertiary)
            .frame(width: 36, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: 20)
            .contentShape(.rect)
            .overlay(alignment: .bottom) { Divider() }
            .gesture(resize(limits: limits))
            .accessibilityElement()
            .accessibilityLabel("Editor height")
            .accessibilityValue("\(Int(height)) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: height = (height + 40).clamped(to: limits)
                case .decrement: height = (height - 40).clamped(to: limits)
                @unknown default: break
                }
            }
    }

    private func resize(limits: ClosedRange<Double>) -> some Gesture {
        // Measured in the window: the divider moves with the drag, so in its own coordinates each
        // move would undo the last.
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating($dragStart) { _, start, _ in start = start ?? height.clamped(to: limits) }
            .onChanged { value in
                height = ((dragStart ?? height) + value.translation.height).clamped(to: limits)
            }
    }
}

extension BinaryFloatingPoint {
    func clamped(to limits: ClosedRange<Self>) -> Self {
        min(max(self, limits.lowerBound), limits.upperBound)
    }
}
#endif
