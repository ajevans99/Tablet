import SQLiteCore
import SwiftUI

enum InspectorPane: String, Codable {
    case selection, column, database

    /// The pane last shown in any window, which new windows start with.
    static var last: InspectorPane {
        get { UserDefaults.standard.string(forKey: "InspectorPane").flatMap(InspectorPane.init) ?? .selection }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "InspectorPane") }
    }
}

/// The window's trailing inspector: the focused cell and its row, statistics of its column, or
/// database details.
struct InspectorView: View {
    @Bindable var session: DatabaseSession
    /// On iPhone the inspector is a sheet over the rows, with a bar of its own.
    var isSheet = false
    private var pane: InspectorPane { session.inspectorPane }

    var body: some View {
        #if os(macOS)
        panes
        #else
        if isSheet {
            NavigationStack {
                panes
                    .navigationTitle(title)
                    .windowSubtitle(subtitle)
                    .toolbarTitleDisplayMode(.inline)
                    // Without these, the bar takes on the document's title and Back button.
                    .toolbarRole(.navigationStack)
                    .navigationBarBackButtonHidden()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", systemImage: "xmark") { session.showsInspector = false }
                        }
                        // The sheet covers the rows, so it has buttons for the previous and next one.
                        if pane == .selection, let (grid, focus) = focus {
                            ToolbarItemGroup(placement: .primaryAction) {
                                Button("Previous Row", systemImage: "chevron.up") { rowButtonTapped(focus.row - 1, in: grid) }
                                    .disabled(!grid.hasRow(focus.row - 1))
                                Button("Next Row", systemImage: "chevron.down") { rowButtonTapped(focus.row + 1, in: grid) }
                                    .disabled(!grid.hasRow(focus.row + 1))
                            }
                        }
                    }
            }
            .presentationBackground(Color(.systemGroupedBackground))
        } else {
            panes
        }
        #endif
    }

    #if !os(macOS)
    private var focus: (grid: GridModel, focus: GridModel.Focus)? {
        guard let grid = session.grid, let focus = grid.focus, grid.columns.indices.contains(focus.column) else { return nil }
        return (grid, focus)
    }

    private var title: String {
        switch pane {
        case .selection: focus.map { $0.grid.title(of: $0.focus) } ?? String(localized: "Selection")
        case .column: String(localized: "Column Statistics")
        case .database: session.database.url.lastPathComponent
        }
    }

    private var subtitle: String {
        guard pane == .selection, let focus else { return "" }
        return focus.grid.keyDescription(of: focus.focus) ?? ""
    }

    private func rowButtonTapped(_ row: Int, in grid: GridModel) {
        Platform.play(.selection)
        grid.focusRow(row)
        // VoiceOver stays on the button, away from the title that says which row it is now.
        Platform.announce(title)
    }
    #endif

    private var panes: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $session.inspectorPane.playing(.selection)) {
                Text("Selection").tag(InspectorPane.selection)
                Text("Column").tag(InspectorPane.column)
                Text("Database").tag(InspectorPane.database)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, isSheet ? ValueCard.margin : 12)
            .padding(.vertical, 8)
            switch pane {
            case .selection:
                SelectionInspector(session: session, isSheet: isSheet)
            case .column:
                ColumnInspector(session: session)
                    .contentMargins(.top, isSheet ? 12 : nil, for: .scrollContent)
            case .database:
                Form {
                    DatabaseSection(opened: session.opened)
                    OpenDiagnosticsSection(opened: session.opened)
                }
                .formStyle(.grouped)
            }
        }
    }
}

private struct SelectionInspector: View {
    var session: DatabaseSession
    var isSheet: Bool

    var body: some View {
        if let grid = session.grid, let focus = grid.focus, grid.columns.indices.contains(focus.column) {
            RowInspector(session: session, grid: grid, focus: focus, isSheet: isSheet)
        } else if session.grid?.rowCount == .exact(0) {
            ContentUnavailableView("No Rows", systemImage: "tablecells", description: Text("There aren’t any rows to inspect."))
                .frame(maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("No Selection", systemImage: "tablecells")
            } description: {
                #if os(macOS)
                Text("Select a row to see its values. Command-click a foreign key to open the row it references.")
                #else
                Text("Select a row to see its values. To open the row a foreign key references, select the key and tap its arrow.")
                #endif
            }
            .frame(maxHeight: .infinity)
        }
    }
}

private struct DatabaseSection: View {
    var opened: OpenedDatabase

    var body: some View {
        let info = opened.info
        Section("Database") {
            if let size = info.fileSize {
                LabeledContent("File size", value: size.formatted(.byteCount(style: .file)))
            }
            LabeledContent("Journal mode", value: info.journalMode.uppercased())
            LabeledContent("Page size", value: Int64(info.pageSize).formatted(.byteCount(style: .memory)))
            LabeledContent("Pages", value: info.pageCount.formatted())
            LabeledContent("Free pages", value: info.freelistCount.formatted())
            LabeledContent("Encoding", value: info.encoding)
            LabeledContent("User version", value: String(info.userVersion))
            if info.applicationID != 0 {
                LabeledContent("Application ID", value: String(format: "0x%08X", info.applicationID))
            }
            LabeledContent("SQLite", value: info.sqliteVersion)
        }
    }
}

private struct OpenDiagnosticsSection: View {
    var opened: OpenedDatabase
    @AppStorage(Preferences.showsPerformanceDetailsKey) private var showsPerformanceDetails = false

    var body: some View {
        Section("Access") {
            LabeledContent("Mode", value: opened.database.mode == .immutable ? "Immutable snapshot" : "Read-only")
            if let reason = opened.fallbackReason {
                LabeledContent("Reason") {
                    Text(reason).font(.caption).textSelection(.enabled)
                }
            }
            // Missing sidecars are the normal case for a rollback-journal database.
            ForEach(opened.sidecarsAfterOpen.filter { $0.exists || showsPerformanceDetails }, id: \.kind) { status in
                LabeledContent(Self.title(for: status.kind)) {
                    Text(sidecarDescription(status))
                }
            }
            if !opened.sidecarGrants.isEmpty {
                LabeledContent("Sidecar access") {
                    let granted = opened.sidecarGrants.filter(\.succeeded).count
                    Text("\(granted) of \(opened.sidecarGrants.count) granted")
                }
            }
        }
        if showsPerformanceDetails {
            Section("Open Timings") {
                ForEach(opened.steps, id: \.name) { step in
                    LabeledContent(Self.title(forStep: step.name)) {
                        Text("\(step.milliseconds, format: .number.precision(.fractionLength(2))) ms").monospacedDigit()
                    }
                }
            }
        }
    }

    private static func title(for kind: SidecarKind) -> String {
        switch kind {
        case .wal: "Write-ahead log (\(kind.rawValue))"
        case .shm: "Shared memory (\(kind.rawValue))"
        case .journal: "Rollback journal (\(kind.rawValue))"
        }
    }

    /// The reader names its steps for the `TABLET_OPEN` log line; these are for people.
    private static func title(forStep name: String) -> String {
        switch name {
        case "header": "File header"
        case "sidecarAccess": "Sidecar access"
        case "connect": "Connection"
        case "schema": "Schema"
        case "info": "Database details"
        case "firstPage": "First rows"
        default: name
        }
    }

    private func sidecarDescription(_ status: SidecarStatus) -> String {
        guard status.exists else { return "None" }
        var access: [String] = []
        if status.isReadable { access.append("readable") }
        if status.isWritable { access.append("writable") }
        return access.isEmpty ? "Present, no access" : "Present, " + access.joined(separator: " and ")
    }
}
