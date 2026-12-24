import SQLiteCore
import SwiftUI

/// A query: its SQL above, and below, the rows it returned in the same grid tables use.
struct QueryDetailView: View {
    var session: DatabaseSession
    var query: QueryEditor

    var body: some View {
        #if os(macOS)
        VSplitView {
            editor
                .frame(minHeight: 64, idealHeight: 170, maxHeight: .infinity)
            resultsPane
                .frame(minHeight: 160, maxHeight: .infinity)
                .layoutPriority(1)
        }
        .modifier(NoticeOverlay(session: session))
        #else
        EditorSplit {
            editor
        } header: {
            QueryBar(session: session, query: query)
        } results: {
            results
        }
        .modifier(NoticeOverlay(session: session))
        #endif
    }

    private var editor: some View {
        SQLEditorView(editor: query) { [weak session] partial, qualifier, statement in
            session?.completionCatalog.completions(partial: partial, qualifier: qualifier, statement: statement) ?? []
        }
    }

    #if os(macOS)
    private var resultsPane: some View {
        VStack(spacing: 0) {
            QueryBar(session: session, query: query)
            results
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    #endif

    @ViewBuilder private var results: some View {
        if let result = query.result {
            VStack(spacing: 0) {
                if case .failed(let message) = query.status {
                    QueryMessage(message: message, isError: true)
                }
                if result.prepared.isTruncated {
                    QueryMessage(
                        message:
                            "Showing the first \(SQLiteDatabase.querySnapshotLimit.formatted()) rows. Tablet can’t page this statement, so it keeps only that many.",
                        isError: false
                    )
                }
                DataGrid(model: result.grid, actions: session.gridActions(for: result.grid))
                    .overlay { NoMatchesOverlay(session: session, grid: result.grid) }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        StatusBar(session: session, grid: result.grid, leading: Self.timing(result.elapsed))
                    }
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
        } else if case .failed(let message) = query.status {
            ContentUnavailableView {
                Label("Couldn’t Run the Query", systemImage: "exclamationmark.triangle")
                    .symbolEffectOnAppear(.wiggle)
            } description: {
                Text(message)
                    .textSelection(.enabled)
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
                    "Type SQL above and tap Run to run the selected text or the statement at the insertion point. Matching table and column names appear as you type. Tablet opens databases read-only, so queries can’t change anything."
                )
                #endif
            }
        }
    }

    private static func timing(_ elapsed: Duration) -> String {
        let milliseconds = elapsed / .milliseconds(1)
        return milliseconds < 1_000
            ? "\(milliseconds.formatted(.number.precision(.fractionLength(0)))) ms"
            : "\((milliseconds / 1_000).formatted(.number.precision(.fractionLength(2)))) s"
    }
}

/// Run, Stop and History, between the SQL and its rows.
private struct QueryBar: View {
    var session: DatabaseSession
    var query: QueryEditor

    var body: some View {
        HStack(spacing: 8) {
            // One button that turns from Run into Stop and back, so it doesn't jump or flash.
            Button {
                if query.isRunning {
                    session.stop()
                } else {
                    session.runQuery()
                    #if !os(macOS)
                    Platform.dismissKeyboard()
                    #endif
                }
            } label: {
                Label(query.isRunning ? "Stop" : "Run", systemImage: query.isRunning ? "stop.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .frame(minWidth: 48)
            }
            .buttonStyle(.borderedProminent)
            .tint(query.isRunning ? Color.secondary : nil)
            .help(query.isRunning ? "Stop the query (⌘.)" : "Run the selected text or the statement at the insertion point (⌘Return)")
            .animation(.snappy(duration: 0.2), value: query.isRunning)
            Spacer()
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
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Statements you’ve run in this database")
        }
        .labelStyle(.titleAndIcon)
        #if os(macOS)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
        #else
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        #endif
        .overlay(alignment: .bottom) { Divider() }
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

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundStyle(isError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            Text(message)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

#if !os(macOS)
/// The editor, and over its lower part a panel with the results. The panel's header drags to
/// resize it, like a sheet's.
private struct EditorSplit<Editor: View, Header: View, Results: View>: View {
    @ViewBuilder var editor: Editor
    @ViewBuilder var header: Header
    @ViewBuilder var results: Results
    /// The one height behind both dragging and settling, so letting go never makes it jump.
    @State private var height = EditorHeight.saved
    /// The height when the drag began, while there's one.
    @State private var dragStart: Double?
    @GestureState private var isDragging = false
    /// The height the panel last snapped to on iPhone, where it rests at one of three; a haptic
    /// marks each change, as a sheet's detents do.
    @State private var detent: Double? = EditorHeight.saved
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let limits = EditorHeight.minimum...max(geometry.size.height - 160, EditorHeight.minimum)
            VStack(spacing: 0) {
                editor
                    .frame(height: dragStart == nil ? height.clamped(to: limits) : height)
                panel(limits: limits)
            }
        }
        .background(Color(.systemBackground))
        .sensoryFeedback(.levelChange, trigger: detent)
    }

    private func panel(limits: ClosedRange<Double>) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24, style: .continuous)
        return VStack(spacing: 0) {
            VStack(spacing: 6) {
                grabber(limits: limits)
                header
            }
            .contentShape(.rect)
            .gesture(resize(limits: limits))
            // The system can cancel a drag, which then never ends.
            .onChange(of: isDragging) {
                if !isDragging, dragStart != nil { settle(at: rest(for: height, from: height, in: limits)) }
            }
            results
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.bar)
        .clipShape(shape)
        .background { shape.fill(Color(.systemBackground).shadow(.drop(color: .black.opacity(0.14), radius: 8, y: -2))) }
    }

    private func grabber(limits: ClosedRange<Double>) -> some View {
        Capsule()
            .fill(.tertiary)
            .frame(width: 36, height: 5)
            .padding(.top, 6)
            .frame(maxWidth: .infinity)
            .accessibilityElement()
            .accessibilityLabel("Editor height")
            .accessibilityValue("\(Int(height)) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: settle(at: (height + 40).clamped(to: limits))
                case .decrement: settle(at: (height - 40).clamped(to: limits))
                @unknown default: break
                }
            }
    }

    private func resize(limits: ClosedRange<Double>) -> some Gesture {
        // Measured in the window: the header moves with the drag, so in its own coordinates each
        // move would undo the last.
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($isDragging) { _, isDragging, _ in isDragging = true }
            .onChanged { value in
                let start = dragStart ?? height.clamped(to: limits)
                dragStart = start
                height = Self.resist(start + value.translation.height, beyond: limits)
            }
            .onEnded { value in
                let momentum = value.predictedEndTranslation.height - value.translation.height
                settle(at: rest(for: height + momentum, from: height, in: limits))
            }
    }

    private func settle(at target: Double) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
            dragStart = nil
            height = target
        }
        if horizontalSizeClass == .compact { detent = target }
        EditorHeight.saved = target
    }

    /// Where the panel settles. On iPhone, as a sheet does, at the nearest of three heights to
    /// where the drag was heading; with more room, where it was let go.
    private func rest(for predicted: Double, from released: Double, in limits: ClosedRange<Double>) -> Double {
        guard horizontalSizeClass == .compact else { return released.clamped(to: limits) }
        let middle = min(EditorHeight.standard, limits.upperBound)
        return [limits.lowerBound, middle, limits.upperBound].min { abs($0 - predicted) < abs($1 - predicted) } ?? middle
    }

    /// Follows the finger within `limits`, and gives less and less past them.
    private static func resist(_ height: Double, beyond limits: ClosedRange<Double>) -> Double {
        let clamped = height.clamped(to: limits)
        let excess = height - clamped
        return clamped + excess.sign.factor * 24 * (1 - exp(-abs(excess) / 80))
    }
}

/// The height last chosen for the editor, for the next query. In the app's preferences, because
/// scene storage keeps nothing for the sample, which is shown outside a document's scene.
private enum EditorHeight {
    static let standard = 180.0
    static let minimum = 88.0
    private static let key = "QueryEditorHeight"

    static var saved: Double {
        get { UserDefaults.standard.object(forKey: key) as? Double ?? standard }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

extension Double {
    fileprivate func clamped(to limits: ClosedRange<Double>) -> Double {
        min(max(self, limits.lowerBound), limits.upperBound)
    }
}

extension FloatingPointSign {
    fileprivate var factor: Double { self == .minus ? -1 : 1 }
}
#endif
