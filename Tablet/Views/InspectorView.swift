import SQLiteCore
import SwiftUI

struct InspectorView: View {
    var session: DatabaseSession

    var body: some View {
        Form {
            if let description = session.selectedDescription {
                TableSection(description: description, rowCount: session.grid?.rowCount)
                ColumnsSection(description: description)
                if !description.indexes.isEmpty {
                    IndexesSection(indexes: description.indexes)
                }
                if !description.foreignKeys.isEmpty {
                    ForeignKeysSection(foreignKeys: description.foreignKeys)
                }
                if let sql = description.sql {
                    Section("Definition") {
                        Text(sql)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            DatabaseSection(opened: session.opened)
            OpenDiagnosticsSection(opened: session.opened)
        }
        .formStyle(.grouped)
    }
}

private struct TableSection: View {
    var description: TableDescription
    var rowCount: RowCount?

    var body: some View {
        Section(description.ref.name) {
            LabeledContent("Kind", value: kind)
            LabeledContent("Rows") {
                switch rowCount {
                case .exact(let n): Text(n.formatted()).monospacedDigit()
                case .estimated(let n): Text("≈ \(n.formatted())").monospacedDigit()
                case .unknown, nil: Text("Unknown")
                }
            }
            LabeledContent("Row key", value: rowKey)
        }
    }

    private var kind: String {
        var parts = [description.summary.kind.rawValue.capitalized]
        if description.summary.isWithoutRowID { parts.append("WITHOUT ROWID") }
        if description.summary.isStrict { parts.append("STRICT") }
        return parts.joined(separator: ", ")
    }

    private var rowKey: String {
        switch description.rowKey {
        case .rowid(let name): description.rowIDAliasColumn.map { "\($0) (rowid)" } ?? name
        case .primaryKey(let columns): columns.joined(separator: ", ")
        case .none: "None (offset paging)"
        }
    }
}

private struct ColumnsSection: View {
    var description: TableDescription

    var body: some View {
        Section("Columns") {
            ForEach(description.columns) { column in
                HStack(spacing: 6) {
                    Image(systemName: ColumnHeader.symbolName(for: column.presentation))
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    Text(column.name)
                        .lineLimit(1)
                    if column.primaryKeyPosition > 0 {
                        Image(systemName: "key.fill")
                            .foregroundStyle(.orange)
                            .imageScale(.small)
                            .help("Primary key")
                    }
                    Spacer()
                    Text(column.declaredType.isEmpty ? "—" : column.declaredType)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    if column.isNotNull {
                        Text("NN")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .help("NOT NULL")
                    }
                }
            }
        }
    }
}

private struct IndexesSection: View {
    var indexes: [IndexInfo]

    var body: some View {
        Section("Indexes") {
            ForEach(indexes) { index in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(index.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if index.isUnique { Text("Unique").font(.caption).foregroundStyle(.secondary) }
                        if index.isPartial { Text("Partial").font(.caption).foregroundStyle(.secondary) }
                    }
                    Text(index.columns.joined(separator: ", "))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct ForeignKeysSection: View {
    var foreignKeys: [ForeignKeyInfo]

    var body: some View {
        Section("Foreign Keys") {
            ForEach(foreignKeys) { fk in
                LabeledContent(fk.originColumns.joined(separator: ", ")) {
                    Text("→ \(fk.destinationTable)(\(fk.destinationColumns.map { $0 ?? "pk" }.joined(separator: ", ")))")
                        .font(.caption.monospaced())
                }
            }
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
