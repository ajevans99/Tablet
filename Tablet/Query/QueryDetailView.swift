import SQLiteCore
import SwiftUI

/// A query: its SQL above, and below, the rows it returned in the same grid tables use.
struct QueryDetailView: View {
    var session: DatabaseSession
    var query: QueryEditor

    var body: some View {
        VSplitView {
            SQLEditorView(editor: query) { [weak session] partial, qualifier, statement in
                session?.completionCatalog.completions(partial: partial, qualifier: qualifier, statement: statement) ?? []
            }
            .frame(minHeight: 64, idealHeight: 170, maxHeight: .infinity)
            VStack(spacing: 0) {
                QueryBar(session: session, query: query)
                results
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minHeight: 160, maxHeight: .infinity)
            .layoutPriority(1)
        }
        .modifier(NoticeOverlay(session: session))
    }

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
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        StatusBar(session: session, grid: result.grid, leading: Self.timing(result.elapsed))
                    }
                    .opacity(query.isRunning ? 0.4 : 1)
                    .overlay {
                        if query.isRunning { RunningView(session: session) }
                    }
            }
        } else if query.isRunning {
            RunningView(session: session)
        } else if case .failed(let message) = query.status {
            ContentUnavailableView {
                Label("Couldn’t Run the Query", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
                    .textSelection(.enabled)
            }
        } else {
            ContentUnavailableView {
                Label("Run a Query", systemImage: "play")
            } description: {
                Text(
                    "Type SQL above and press Command-Return to run the selected text or the statement at the insertion point. Press Esc to complete table and column names. Tablet opens databases read-only, so queries can’t change anything."
                )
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
            if query.isRunning {
                Button("Stop", systemImage: "stop.fill") { session.stop() }
                    .help("Stop the query (⌘.)")
            } else {
                Button("Run", systemImage: "play.fill") { session.runQuery() }
                    .buttonStyle(.borderedProminent)
                    .help("Run the selected text or the statement at the insertion point (⌘Return)")
            }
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
        .controlSize(.small)
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private static func title(of entry: QueryHistoryEntry) -> String {
        let line = entry.sql.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        let short = line.count > 70 ? String(line.prefix(70)) + "…" : line
        return "\(short) — \(entry.date.formatted(.relative(presentation: .named)))"
    }
}

private struct RunningView: View {
    var session: DatabaseSession

    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("Running…")
                .foregroundStyle(.secondary)
            Button("Stop") { session.stop() }
        }
        .padding(20)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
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
