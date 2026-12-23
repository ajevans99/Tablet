import SQLiteCore
import SwiftUI

#if os(macOS)
import AppKit
#endif

#if os(macOS)
/// File > Compare With…: picks the file to compare the frontmost database with and opens a
/// window listing what changed from one to the other.
@MainActor enum ComparisonWindow {
    static let id = "compare"

    static func chooseFile(comparingWith session: DatabaseSession, openWindow: OpenWindowAction) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = DatabaseDocument.readableContentTypes
        panel.canChooseDirectories = false
        panel.directoryURL = session.database.url.deletingLastPathComponent()
        panel.prompt = String(localized: "Compare")
        panel.message = String(
            localized: "Choose a database to compare with “\(session.database.url.lastPathComponent)”, such as a copy after a migration.")
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            open(comparing: session, with: url, openWindow: openWindow)
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    static func open(comparing session: DatabaseSession, with url: URL, openWindow: OpenWindowAction) {
        let model = ComparisonModel(session: session, after: url)
        openWindow(id: id, value: model.id)
    }
}

struct ComparisonView: View {
    var id: UUID?
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        if let id, let model = ComparisonModel.model(for: id) {
            ComparisonContent(model: model)
                .background { WindowReader { model.attach(to: $0) } }
        } else {
            // Comparisons aren't restored; one SwiftUI brings back anyway has nothing to show.
            Color.clear.onAppear { dismissWindow() }
        }
    }
}
#else
/// Compare With…: the comparison in a sheet over the database it starts from.
struct ComparisonSheet: View {
    var model: ComparisonModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ComparisonContent(model: model, done: { dismiss() })
            .onAppear { model.start() }
            .onDisappear { model.close() }
    }
}
#endif

private struct ComparisonContent: View {
    @Bindable var model: ComparisonModel
    /// Closes the sheet the comparison is in. On the Mac it's in a window instead.
    var done: (() -> Void)?
    @AppStorage("CompareShowsOnlyDifferences") private var showsOnlyDifferences = false

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 400)
                #if !os(macOS)
            // In a sheet, and on iPhone where the columns collapse, only a column's own bar
            // shows. Without the role, it takes on the document's leading title and Back button.
            .navigationTitle("Comparison")
            .windowSubtitle("\(model.beforeName) → \(model.afterName)")
            .toolbarTitleDisplayMode(.inline)
            .toolbarRole(.navigationStack)
            .navigationBarBackButtonHidden()
            .toolbar { toolbarContent }
                #endif
        } detail: {
            detail
        }
        #if os(macOS)
        .navigationTitle("\(model.beforeName) → \(model.afterName)")
        .windowSubtitle(String(localized: "Comparison"))
        .toolbar { toolbarContent }
        #endif
        .safeAreaInset(edge: .top, spacing: 0) {
            if let notice = staleNotice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .symbolRenderingMode(.multicolor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.yellow.opacity(0.15))
            }
        }
    }

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        if let done {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done", systemImage: "xmark", action: done)
            }
        }
        ToolbarItem {
            Toggle("Only Differences", systemImage: "line.3.horizontal.decrease", isOn: $showsOnlyDifferences)
                .help("Show only tables that differ")
        }
    }

    /// Either side opened without its write-ahead log can be missing recent changes.
    private var staleNotice: String? {
        let names = [
            model.beforeMode == .immutable ? model.beforeName : nil,
            model.afterMode == .immutable ? model.afterName : nil,
        ].compactMap(\.self)
        guard !names.isEmpty else { return nil }
        return String(
            localized: "Tablet opened \(names.formatted()) without the write-ahead log, so the comparison may miss recent changes.")
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $model.selection) {
            Label("Schema", systemImage: "list.bullet.rectangle")
                .badge(model.schema.map { $0.changes.count } ?? 0)
                .tag(ComparisonModel.Item.schema)
            if !model.tables.isEmpty {
                Section("Tables") {
                    ForEach(shownTables) { entry in
                        TableRow(entry: entry, result: model.results[entry.name], isComparing: model.comparing == entry.name)
                            .tag(ComparisonModel.Item.table(entry.name))
                    }
                }
            }
        }
        .overlay {
            if case .opening = model.state {
                ProgressView()
            }
        }
    }

    private var shownTables: [ComparisonModel.TableEntry] {
        guard showsOnlyDifferences else { return model.tables }
        return model.tables.filter { entry in
            if entry.object.change != .unchanged { return true }
            if entry.object.isVirtual { return false }
            if case .compared(let rows) = model.results[entry.name], rows.isIdentical { return false }
            return true
        }
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        switch model.state {
        case .opening:
            ProgressView("Comparing…")
        case .failed(let message):
            ContentUnavailableView("Couldn’t Compare", systemImage: "exclamationmark.triangle", description: Text(message))
        case .ready:
            switch model.selection {
            case .schema?:
                if let schema = model.schema {
                    SchemaComparisonView(schema: schema, beforeName: model.beforeName, afterName: model.afterName)
                }
            case .table(let name)?:
                if let entry = model.entry(named: name) {
                    TableComparisonView(model: model, entry: entry)
                        .id(name)
                }
            case nil:
                ContentUnavailableView("Nothing Selected", systemImage: "sidebar.left", description: Text("Select the schema or a table."))
            }
        }
    }
}

// MARK: - Sidebar row

private struct TableRow: View {
    var entry: ComparisonModel.TableEntry
    var result: ComparisonModel.TableResult?
    var isComparing: Bool

    var body: some View {
        HStack(spacing: 6) {
            Label {
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.entity ?? entry.name).lineLimit(1)
                    if entry.entity != nil {
                        Text(entry.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } icon: {
                Image(systemName: "tablecells")
            }
            Spacer(minLength: 4)
            status
        }
    }

    @ViewBuilder private var status: some View {
        switch entry.object.change {
        case .added:
            Tag(text: String(localized: "Added"), color: .green)
        case .removed:
            Tag(text: String(localized: "Removed"), color: .red)
        case .changed, .unchanged:
            HStack(spacing: 4) {
                if entry.object.change == .changed {
                    Image(systemName: "pencil")
                        .foregroundStyle(.orange)
                        .help("Definition changed")
                }
                if entry.object.isVirtual {
                    Tag(text: String(localized: "Virtual"), color: .secondary)
                } else {
                    rowStatus
                }
            }
        }
    }

    @ViewBuilder private var rowStatus: some View {
        switch result {
        case nil:
            if isComparing { ProgressView().controlSize(.mini) }
        case .failed(let message)?:
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .help(message)
        case .compared(let rows)?:
            if rows.unavailable != nil {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(.secondary)
                    .help("Rows can’t be matched")
            } else if rows.isIdentical {
                Image(systemName: "equal")
                    .foregroundStyle(.tertiary)
                    .help("Same rows")
            } else {
                RowCounts(rows: rows)
            }
        }
    }
}

/// `−1 +2 ~3`: removed, added and changed rows, those that aren't zero.
private struct RowCounts: View {
    var rows: RowComparison

    var body: some View {
        HStack(spacing: 4) {
            if rows.removed > 0 { Text("−\(rows.removed.formatted(.number.notation(.compactName)))").foregroundStyle(.red) }
            if rows.added > 0 { Text("+\(rows.added.formatted(.number.notation(.compactName)))").foregroundStyle(.green) }
            if rows.changed > 0 { Text("~\(rows.changed.formatted(.number.notation(.compactName)))").foregroundStyle(.orange) }
        }
        .font(.caption.monospacedDigit())
        .help("\(rows.removed.formatted()) removed, \(rows.added.formatted()) added, \(rows.changed.formatted()) changed")
    }
}

private struct Tag: View {
    var text: String
    var color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: .capsule)
    }
}

// MARK: - Schema

private struct SchemaComparisonView: View {
    var schema: SchemaComparison
    var beforeName: String
    var afterName: String

    var body: some View {
        let changes = schema.changes
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Schema").font(.title2.bold())
                    Text(summary(changes)).foregroundStyle(.secondary)
                }
                if changes.isEmpty {
                    ContentUnavailableView(
                        "Same Schema", systemImage: "checkmark.circle",
                        description: Text("Both databases have the same tables, views, indexes, and triggers."))
                } else {
                    ForEach(changes) { object in
                        SchemaChangeCard(object: object, beforeName: beforeName, afterName: afterName)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func summary(_ changes: [SchemaComparison.Object]) -> String {
        var parts = [changes.count == 1 ? String(localized: "1 change") : String(localized: "\(changes.count) changes")]
        let added = changes.count { $0.change == .added }
        let removed = changes.count { $0.change == .removed }
        let changed = changes.count { $0.change == .changed }
        if !changes.isEmpty {
            parts.append(String(localized: "\(added) added, \(removed) removed, \(changed) changed"))
        }
        if schema.beforeUserVersion != schema.afterUserVersion {
            parts.append(String(localized: "user_version \(schema.beforeUserVersion) → \(schema.afterUserVersion)"))
        } else {
            parts.append(String(localized: "user_version \(schema.afterUserVersion)"))
        }
        return parts.joined(separator: " · ")
    }
}

private struct SchemaChangeCard: View {
    var object: SchemaComparison.Object
    var beforeName: String
    var afterName: String
    @State private var showsSQL = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ChangeSymbol(change: object.change)
                Text(object.type.capitalized).foregroundStyle(.secondary)
                Text(object.name).font(.headline).textSelection(.enabled)
                if object.type == "index" || object.type == "trigger" {
                    Text("on \(object.table)").foregroundStyle(.secondary)
                }
                Spacer()
            }
            if !object.columns.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                    ForEach(object.columns, id: \.name) { column in
                        GridRow {
                            ChangeSymbol(change: column.change.objectChange)
                            Text(column.name).fontWeight(.medium)
                            Text(description(of: column))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(.leading, 4)
            }
            DisclosureGroup("SQL", isExpanded: $showsSQL) {
                VStack(alignment: .leading, spacing: 10) {
                    if let sql = object.beforeSQL {
                        CodeBlock(sql: sql, caption: object.afterSQL == nil ? nil : String(localized: "Before: \(beforeName)"))
                    }
                    if let sql = object.afterSQL {
                        CodeBlock(sql: sql, caption: object.beforeSQL == nil ? nil : String(localized: "After: \(afterName)"))
                    }
                }
                .padding(.top, 6)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }

    private func description(of column: SchemaComparison.ColumnChange) -> String {
        // A column that moved within a composite key is otherwise described the same.
        let movedInKey = column.change == .changed && column.before?.primaryKeyPosition != column.after?.primaryKeyPosition
        let before = column.before.map { definition($0, keyPosition: movedInKey) } ?? ""
        let after = column.after.map { definition($0, keyPosition: movedInKey) } ?? ""
        return switch column.change {
        case .added: after
        case .removed: before
        case .changed: "\(before) → \(after)"
        }
    }

    /// `INTEGER NOT NULL DEFAULT 0`: the column as its table declares it.
    private func definition(_ column: ColumnInfo, keyPosition: Bool = false) -> String {
        var parts: [String] = [column.declaredType.isEmpty ? String(localized: "no type") : column.declaredType]
        if column.primaryKeyPosition > 0 {
            parts.append(keyPosition ? "PRIMARY KEY " + String(localized: "part \(column.primaryKeyPosition)") : "PRIMARY KEY")
        }
        if column.isNotNull { parts.append("NOT NULL") }
        if let value = column.defaultValueSQL { parts.append("DEFAULT \(value)") }
        if column.hidden == 2 { parts.append("GENERATED VIRTUAL") }
        if column.hidden == 3 { parts.append("GENERATED STORED") }
        return parts.joined(separator: " ")
    }
}

private struct ChangeSymbol: View {
    var change: SchemaComparison.Object.Change

    var body: some View {
        switch change {
        case .added:
            Image(systemName: "plus.circle.fill").foregroundStyle(.green).help("Added")
        case .removed:
            Image(systemName: "minus.circle.fill").foregroundStyle(.red).help("Removed")
        case .changed:
            Image(systemName: "pencil.circle.fill").foregroundStyle(.orange).help("Changed")
        case .unchanged:
            Image(systemName: "equal.circle").foregroundStyle(.secondary)
        }
    }
}

extension SchemaComparison.ColumnChange.Change {
    fileprivate var objectChange: SchemaComparison.Object.Change {
        switch self {
        case .added: .added
        case .removed: .removed
        case .changed: .changed
        }
    }
}

// MARK: - Table

private struct TableComparisonView: View {
    var model: ComparisonModel
    var entry: ComparisonModel.TableEntry
    @State private var kind: Kind?

    enum Kind: Hashable { case changed, added, removed }

    var body: some View {
        switch entry.object.change {
        case .added, .removed:
            onlyOneSide
        case .changed, .unchanged:
            if entry.object.isVirtual {
                virtualTable
            } else {
                rowResult
            }
        }
    }

    @ViewBuilder private var rowResult: some View {
        switch model.results[entry.name] {
        case nil:
            ProgressView("Comparing rows…")
        case .failed(let message)?:
            ContentUnavailableView("Couldn’t Compare Rows", systemImage: "exclamationmark.triangle", description: Text(message))
        case .compared(let rows)?:
            compared(rows)
        }
    }

    private var virtualTable: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                title
                Text("Tablet doesn’t compare the rows of virtual tables, such as full-text indexes, because a module provides them.")
                    .foregroundStyle(.secondary)
                if let before = entry.object.beforeSQL, let after = entry.object.afterSQL, before != after {
                    CodeBlock(sql: before, caption: String(localized: "Before: \(model.beforeName)"))
                    CodeBlock(sql: after, caption: String(localized: "After: \(model.afterName)"))
                } else if let sql = entry.object.afterSQL ?? entry.object.beforeSQL {
                    CodeBlock(sql: sql)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.entity ?? entry.name).font(.title2.bold()).textSelection(.enabled)
            if entry.entity != nil {
                Text(entry.name).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private var onlyOneSide: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                title
                Text(
                    entry.object.change == .added
                        ? "Only \(model.afterName) has this table." : "Only \(model.beforeName) has this table."
                )
                .foregroundStyle(.secondary)
                if let sql = entry.object.afterSQL ?? entry.object.beforeSQL {
                    CodeBlock(sql: sql)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func compared(_ rows: RowComparison) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                title
                Text(countsLine(rows)).foregroundStyle(.secondary)
                if rows.unavailable == nil {
                    HStack(spacing: 14) {
                        Stat(count: rows.removed, label: String(localized: "removed"), color: .red)
                        Stat(count: rows.added, label: String(localized: "added"), color: .green)
                        Stat(count: rows.changed, label: String(localized: "changed"), color: .orange)
                        Stat(count: rows.unchanged, label: String(localized: "unchanged"), color: .secondary)
                    }
                }
                if !rows.onlyBefore.isEmpty || !rows.onlyAfter.isEmpty {
                    Label(notComparedNote(rows), systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding([.horizontal, .top], 20)

            if rows.unavailable != nil {
                ContentUnavailableView(
                    "Rows Can’t Be Matched", systemImage: "key",
                    description: Text("The primary key changed, and this WITHOUT ROWID table has no other way to match rows."))
            } else if rows.isIdentical {
                ContentUnavailableView(
                    "Same Rows", systemImage: "checkmark.circle",
                    description: Text(sameRowsText(rows)))
            } else {
                differences(rows)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func countsLine(_ rows: RowComparison) -> String {
        let before = rows.beforeCount == 1 ? String(localized: "1 row") : String(localized: "\(rows.beforeCount.formatted()) rows")
        var line = String(localized: "\(before) in \(model.beforeName) · \(rows.afterCount.formatted()) in \(model.afterName)")
        if rows.unavailable == nil {
            line += " · " + String(localized: "matched by \(rows.key.joined(separator: ", "))")
        }
        return line
    }

    private func sameRowsText(_ rows: RowComparison) -> String {
        switch (rows.afterCount, rows.columns.isEmpty) {
        case (0, _): String(localized: "Both tables are empty.")
        case (1, true): String(localized: "Both tables have the same key.")
        case (1, false): String(localized: "Both tables have the same row.")
        case (let count, true): String(localized: "Both tables have the same \(count.formatted()) keys.")
        case (let count, false): String(localized: "All \(count.formatted()) rows match.")
        }
    }

    private func notComparedNote(_ rows: RowComparison) -> String {
        var parts: [String] = []
        if !rows.onlyBefore.isEmpty {
            parts.append(String(localized: "\(rows.onlyBefore.formatted()) (only in \(model.beforeName))"))
        }
        if !rows.onlyAfter.isEmpty {
            parts.append(String(localized: "\(rows.onlyAfter.formatted()) (only in \(model.afterName))"))
        }
        return String(localized: "Columns not compared: \(parts.joined(separator: "; "))")
    }

    @ViewBuilder private func differences(_ rows: RowComparison) -> some View {
        let shown = kind ?? defaultKind(rows)
        VStack(alignment: .leading, spacing: 8) {
            Picker("Show", selection: Binding(get: { shown }, set: { kind = $0 })) {
                Text("Changed (\(rows.changed.formatted()))").tag(Kind.changed)
                Text("Added (\(rows.added.formatted()))").tag(Kind.added)
                Text("Removed (\(rows.removed.formatted()))").tag(Kind.removed)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.horizontal, 20)

            let (count, listed) =
                switch shown {
                case .changed: (rows.changed, rows.changedRows.count)
                case .added: (rows.added, rows.addedRows.count)
                case .removed: (rows.removed, rows.removedRows.count)
                }
            Group {
                switch shown {
                case .changed:
                    ChangedRowsList(rows: rows)
                case .added:
                    RowsTable(titles: rows.key + rows.columns, rows: rows.addedRows.map { $0.key + ($0.after ?? []) })
                case .removed:
                    RowsTable(titles: rows.key + rows.columns, rows: rows.removedRows.map { $0.key + ($0.before ?? []) })
                }
            }
            .overlay {
                if count == 0 {
                    ContentUnavailableView("None", systemImage: "equal.circle")
                }
            }
            if count > listed {
                Text("Showing the first \(listed.formatted()) of \(count.formatted()), in key order.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
            }
        }
    }

    private func defaultKind(_ rows: RowComparison) -> Kind {
        if rows.changed > 0 { return .changed }
        if rows.added > 0 { return .added }
        return .removed
    }
}

private struct Stat: View {
    var count: Int
    var label: String
    var color: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(count.formatted()).font(.title3.monospacedDigit().weight(.semibold))
                .foregroundStyle(count == 0 ? AnyShapeStyle(.secondary) : AnyShapeStyle(color))
            Text(label).foregroundStyle(.secondary)
        }
    }
}

/// Changed rows, each with its key and the columns that differ, before and after.
private struct ChangedRowsList: View {
    var rows: RowComparison

    var body: some View {
        List {
            ForEach(Array(rows.changedRows.enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: 6) {
                    Text(keyText(row.key))
                        .font(.body.monospaced().weight(.medium))
                        .textSelection(.enabled)
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 4) {
                        // A key that matched under its collation but is stored differently.
                        ForEach(row.changedKeyColumns, id: \.self) { index in
                            change(rows.key[index], from: row.key[index], to: row.afterKey?[index])
                        }
                        ForEach(row.changedColumns, id: \.self) { index in
                            change(rows.columns[index], from: row.before?[index], to: row.after?[index])
                        }
                    }
                    .padding(.leading, 12)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func change(_ column: String, from before: Cell?, to after: Cell?) -> some View {
        let showsTypes = before?.storageClass != after?.storageClass
        return GridRow {
            Text(column).foregroundStyle(.secondary)
            // One cell, so each value is only as wide as it needs.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ComparedValue(cell: before, showsType: showsTypes, tint: .red)
                Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                ComparedValue(cell: after, showsType: showsTypes, tint: .green)
                Spacer(minLength: 0)
            }
        }
    }

    private func keyText(_ key: [Cell]) -> String {
        if rows.key.count == 1 {
            return "\(rows.key[0]) \(key.first?.lineText.text ?? "")"
        }
        return zip(rows.key, key).map { "\($0) \($1.lineText.text)" }.joined(separator: ", ")
    }
}

private struct ComparedValue: View {
    var cell: Cell?
    var showsType: Bool
    var tint: Color

    var body: some View {
        let line = cell?.lineText ?? (text: "", isPlaceholder: true)
        HStack(spacing: 4) {
            Text(line.text)
                .foregroundStyle(line.isPlaceholder ? .secondary : .primary)
                .lineLimit(3)
                .textSelection(.enabled)
            if showsType, let cell {
                Text(cell.storageClass.rawValue)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(tint.opacity(0.12), in: .rect(cornerRadius: 4))
    }
}

/// Added or removed rows, keys first, in a table.
private struct RowsTable: View {
    var titles: [String]
    var rows: [[Cell]]

    private struct Column: Identifiable {
        var id: Int
        var title: String
    }

    private struct Line: Identifiable {
        var id: Int
        var cells: [Cell]
    }

    var body: some View {
        let columns = titles.enumerated().map { Column(id: $0.offset, title: $0.element) }
        let lines = rows.enumerated().map { Line(id: $0.offset, cells: $0.element) }
        Table(lines) {
            TableColumnForEach(columns) { column in
                TableColumn(column.title) { (line: Line) in
                    let text = line.cells[column.id].lineText
                    Text(text.text)
                        .foregroundStyle(text.isPlaceholder ? .secondary : .primary)
                }
                .width(min: 50, ideal: 120)
            }
        }
    }
}
