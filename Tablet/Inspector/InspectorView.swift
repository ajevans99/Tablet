import SQLiteCore
import SwiftUI

enum InspectorPane: String {
    case selection, database
}

/// The window's trailing inspector: the focused cell and its row, or database details.
struct InspectorView: View {
    var session: DatabaseSession
    @AppStorage("InspectorPane") private var pane = InspectorPane.selection

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $pane) {
                Text("Selection").tag(InspectorPane.selection)
                Text("Database").tag(InspectorPane.database)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            switch pane {
            case .selection:
                SelectionInspector(session: session)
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

    var body: some View {
        if let grid = session.grid, let focus = grid.focus, grid.columns.indices.contains(focus.column) {
            RowInspector(session: session, grid: grid, focus: focus)
        } else {
            ContentUnavailableView {
                Label("No Selection", systemImage: "tablecells")
            } description: {
                Text("Select a row to see its values. ⌘-click a foreign key to open the row it refers to.")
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

    var body: some View {
        Section("Open") {
            LabeledContent("Mode", value: opened.database.mode == .immutable ? "Immutable snapshot" : "Read-only")
            if let reason = opened.fallbackReason {
                LabeledContent("Fallback reason") {
                    Text(reason).font(.caption).textSelection(.enabled)
                }
            }
            ForEach(opened.steps, id: \.name) { step in
                LabeledContent(step.name) {
                    Text("\(step.milliseconds, format: .number.precision(.fractionLength(2))) ms").monospacedDigit()
                }
            }
            ForEach(opened.sidecarsAfterOpen, id: \.kind) { status in
                LabeledContent(status.kind.rawValue) {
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
    }

    private func sidecarDescription(_ status: SidecarStatus) -> String {
        guard status.exists else { return "None" }
        var access: [String] = []
        if status.isReadable { access.append("readable") }
        if status.isWritable { access.append("writable") }
        return access.isEmpty ? "Present, no access" : "Present, " + access.joined(separator: " and ")
    }
}
