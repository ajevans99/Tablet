import GRDB
import SQLiteCore
import SwiftUI

/// The focused cell in detail, above a list of every value in its row.
struct RowInspector: View {
    var session: DatabaseSession
    var grid: GridModel
    var focus: GridModel.Focus
    /// In a sheet, the bar names the row.
    var isSheet = false

    @State private var row: Loadable<[Cell]> = .loading
    @State private var value: Loadable<InspectedValue> = .loading
    /// The cell ``value`` is of. While the next one loads, the last one stays, dimmed if it takes
    /// a moment, so the inspector doesn't jump to a spinner and back.
    @State private var loadedValue: ValueRequest?
    /// How the value is shown, as picked for the focused column.
    @State private var chosenMode: ValueMode?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The cell whose whole value was asked for with Show All.
    @State private var wholeValueRequest: ValueRequest?

    private struct RowRequest: Hashable {
        var grid: ObjectIdentifier
        var row: Int
        var locator: RowLocator?
        var spec: QuerySpec
    }

    private struct ValueRequest: Hashable {
        var row: RowRequest
        var column: Int
    }

    private struct ValueLoad: Hashable {
        var request: ValueRequest
        var whole: Bool
    }

    private var rowRequest: RowRequest {
        RowRequest(grid: ObjectIdentifier(grid), row: focus.row, locator: focus.locator, spec: grid.spec)
    }

    private var valueRequest: ValueRequest { ValueRequest(row: rowRequest, column: focus.column) }
    private var column: GridColumn { grid.columns[focus.column] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !isSheet {
                RowHeader(grid: grid, focus: focus)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                Divider()
            }
            valueSection
            if !isSheet { Divider() }
            RowFields(session: session, grid: grid, focus: focus, isSheet: isSheet, cells: row.value)
                .frame(maxHeight: .infinity)
        }
        .task(id: rowRequest) { await loadRow() }
        .onChange(of: focus.column) { chosenMode = nil }
        .task(id: ValueLoad(request: valueRequest, whole: wholeValueRequest == valueRequest)) {
            await loadValue(whole: wholeValueRequest == valueRequest)
        }
    }

    @ViewBuilder private var valueSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            ColumnTitle(column: column, refersToNothing: value.value?.cell.value.isNull == true) {
                session.followForeignKey(grid: grid, row: focus.row, column: focus.column)
            }
            HStack(spacing: 6) {
                if let inspected = value.value {
                    let storageClass = inspected.cell.storageClass
                    // A TEXT column holding text would otherwise read "TEXT TEXT".
                    if !declares(storageClass) {
                        Text(column.declaredType.isEmpty ? "No declared type, stored as" : "\(column.declaredType), stored as")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    StorageBadge(storageClass: storageClass)
                    if let size = sizeDescription(inspected.cell) {
                        Text(size).font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(column.declaredType.isEmpty ? "No declared type" : column.declaredType)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            if column.foreignKeyTarget != nil {
                ReferenceLabel(session: session, grid: grid, cells: row.value, column: focus.column)
                    .font(.callout)
            }
            if let note = value.value?.affinityNote {
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .symbolRenderingMode(.multicolor)
            }
            switch value {
            case .loading:
                DelayedProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 60)
            case .gone:
                Text("This row no longer exists.").foregroundStyle(.secondary)
            case .failed(let message):
                Text(message).foregroundStyle(.secondary).textSelection(.enabled)
            case .loaded(let inspected):
                // One view per cell, so moving to another cell crossfades from the last value.
                ZStack(alignment: .topLeading) {
                    ValueViewer(value: inspected, chosenMode: $chosenMode) {
                        wholeValueRequest = valueRequest
                    }
                    .id(loadedValue)
                    .transition(.opacity)
                }
                .opacity(isValueStale ? 0.5 : 1)
                // Dims only once the next value has taken long enough to notice.
                .animation(isValueStale ? .easeIn(duration: 0.2).delay(0.15) : .easeOut(duration: 0.1), value: isValueStale)
            }
        }
        .padding(.horizontal, isSheet ? 20 : 12)
        .padding(.vertical, 12)
    }

    /// Whether ``value`` is still the last cell's while the focused one loads.
    private var isValueStale: Bool { loadedValue != valueRequest }

    /// Shows a loaded value, crossfading from the last one.
    private func showValue(_ loaded: Loadable<InspectedValue>, for request: ValueRequest) {
        withAnimation(.easeInOut(duration: reduceMotion ? 0.1 : 0.15)) {
            value = loaded
            loadedValue = request
        }
    }

    /// Whether the column's declared type is spelled exactly as `storageClass` (`TEXT`, `INTEGER`…).
    private func declares(_ storageClass: StorageClass) -> Bool {
        column.declaredType.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(storageClass.rawValue) == .orderedSame
    }

    private func sizeDescription(_ cell: Cell) -> String? {
        guard let length = cell.length else { return nil }
        return switch cell.storageClass {
        case .text: length == 1 ? "1 character" : "\(length.formatted()) characters"
        case .blob: length.formatted(.byteCount(style: .file))
        default: nil
        }
    }

    private func loadRow() async {
        guard let locator = focus.locator else { return }
        let database = session.database
        do {
            let cells = try await database.fetchRow(grid.query, at: locator)
            // A load for a row the focus has already left can finish after the current one.
            try Task.checkCancellation()
            row = cells.map { .loaded($0) } ?? .gone
        } catch is CancellationError {
        } catch {
            row = .failed(error.localizedDescription)
        }
    }

    private func loadValue(whole: Bool) async {
        let request = valueRequest
        guard let locator = focus.locator else {
            value = .loading
            loadedValue = request
            return
        }
        let database = session.database
        let query = grid.query
        let column = self.column
        do {
            let limit = whole ? nil : InspectedValue.initialLimit
            let fetched = try await database.fetchCell(query, column: column.name, at: locator, limit: limit)
            try Task.checkCancellation()
            guard var cell = fetched else {
                showValue(.gone, for: request)
                return
            }
            if InspectedValue.wantsWholeBlob(cell),
                let whole = try await database.fetchCell(query, column: column.name, at: locator)
            {
                cell = whole
            }
            let inspected = await InspectedValue.analyze(cell, column: column)
            try Task.checkCancellation()
            showValue(.loaded(inspected), for: request)
        } catch is CancellationError {
        } catch {
            showValue(.failed(error.localizedDescription), for: request)
        }
    }
}

enum Loadable<Value> {
    case loading
    case loaded(Value)
    case gone
    case failed(String)

    var value: Value? {
        if case .loaded(let value) = self { value } else { nil }
    }
}

private struct RowHeader: View {
    var grid: GridModel
    var focus: GridModel.Focus

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(grid.title(of: focus))
                    .font(.headline)
                if let key = grid.keyDescription(of: focus) {
                    Text(key)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            if grid.selectedRows.count > 1 {
                Text("\(grid.selectedRows.count.formatted()) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

}

extension GridModel {
    /// The focused row, by its number in the grid.
    func title(of focus: Focus) -> String {
        String(localized: "Row \((focus.row + 1).formatted())")
    }

    /// The key that finds the focused row, for example `id = 7`.
    func keyDescription(of focus: Focus) -> String? {
        switch focus.locator {
        case .key(let values)?:
            let names = query.rowKey.columns
            if case .rowid = query.rowKey, let alias = description.rowIDAliasColumn {
                return "\(alias) = \(values.first?.plainText ?? "?")"
            }
            return zip(names, values).map { "\($0) = \($1.plainText)" }.joined(separator: ", ")
        case .position?:
            return "Found by position (no row key)"
        case nil:
            return nil
        }
    }
}

private struct ColumnTitle: View {
    var column: GridColumn
    /// A NULL foreign key refers to no row, so there's nothing to open.
    var refersToNothing = false
    var followForeignKey: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: ColumnHeader.symbolName(for: column.presentation))
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(column.title)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            if column.isPrimaryKey {
                Image(systemName: "key.fill")
                    .foregroundStyle(.orange)
                    .imageScale(.small)
                    .help("Primary key")
                    .accessibilityLabel("Primary key")
            }
            Spacer(minLength: 4)
            if let target = column.foreignKeyTarget {
                Button("Open", systemImage: "arrow.right.circle", action: followForeignKey)
                    .labelStyle(.titleAndIcon)
                    .controlSize(.small)
                    .disabled(refersToNothing)
                    .help("Open the referenced row in \(target) (⌘-click in the grid)")
            }
        }
    }
}

struct StorageBadge: View {
    var storageClass: StorageClass

    var body: some View {
        Text(storageClass.rawValue)
            .font(.caption2.weight(.semibold))
            #if os(visionOS)
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(tint, in: .capsule)
            #else
        .foregroundStyle(tint)
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(tint.opacity(0.14), in: .capsule)
            #endif
            .help("How SQLite stored this value")
    }

    private var tint: Color {
        switch storageClass {
        case .null: .secondary
        case .integer: .blue
        case .real: .teal
        case .text: .orange
        case .blob: .purple
        }
    }

    static func symbolName(for storageClass: StorageClass) -> String {
        switch storageClass {
        case .null: "circle.slash"
        case .integer: "number"
        case .real: "x.squareroot"
        case .text: "textformat"
        case .blob: "shippingbox"
        }
    }
}

/// What a foreign-key value refers to: a few words from the referenced row, or that there's no
/// such row. Shows nothing for a NULL.
private struct ReferenceLabel: View {
    var session: DatabaseSession
    var grid: GridModel
    var cells: [Cell]?
    var column: Int
    @State private var reference: DatabaseSession.Reference?

    private struct Load: Hashable {
        var grid: ObjectIdentifier
        var column: Int
        var key: [Cell]?
    }

    /// The row's values for the key, so the label reloads only when they change.
    private var load: Load {
        let names = session.foreignKeys(of: grid, column: column).first?.originColumns ?? []
        let key = cells.map { cells in
            names.compactMap { name in grid.columns.firstIndex { $0.name == name }.flatMap { $0 < cells.count ? cells[$0] : nil } }
        }
        return Load(grid: ObjectIdentifier(grid), column: column, key: key)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            switch reference {
            case .row(let table, let label)?:
                Label {
                    Text(label.map { "\($0) in \(table)" } ?? "A row in \(table)")
                        .lineLimit(1)
                        .truncationMode(.tail)
                } icon: {
                    Image(systemName: "arrow.turn.down.right")
                }
                .foregroundStyle(.secondary)
                .help("The row this value refers to")
            case .missing(let table)?:
                Label("No row in \(table) has this value", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .symbolRenderingMode(.multicolor)
                    .lineLimit(1)
            case nil:
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .task(id: load) {
            reference = nil
            guard let cells else { return }
            let loaded = await session.reference(grid: grid, cells: cells, column: column)
            guard !Task.isCancelled else { return }
            reference = loaded
        }
    }
}

/// Plain rows beside the grid, and cards in a sheet, like the inspector's other panes.
private struct FieldsStyle: ViewModifier {
    var isSheet: Bool

    func body(content: Content) -> some View {
        #if os(macOS)
        content.listStyle(.inset).scrollContentBackground(.hidden)
        #else
        if isSheet {
            content.listStyle(.insetGrouped).contentMargins(.top, 8, for: .scrollContent)
        } else {
            content.listStyle(.inset).scrollContentBackground(.hidden)
        }
        #endif
    }
}

/// Every value in the focused row; selecting one focuses that column.
private struct RowFields: View {
    var session: DatabaseSession
    var grid: GridModel
    var focus: GridModel.Focus
    var isSheet: Bool
    var cells: [Cell]?
    @State private var referrers: [DatabaseSession.Referrers] = []

    private struct ReferrersLoad: Hashable {
        var grid: ObjectIdentifier
        var row: Int
        var cells: [Cell]?
        var dataVersion: Int
    }

    var body: some View {
        List(selection: selection) {
            Section("Values") {
                ForEach(grid.columns.indices, id: \.self) { index in
                    field(index)
                        .tag(index)
                }
            }
            if !referrers.isEmpty {
                Section("Referenced By") {
                    ForEach(referrers) { referrers in
                        ReferrersRow(session: session, grid: grid, row: focus.row, referrers: referrers)
                    }
                }
            }
        }
        .modifier(FieldsStyle(isSheet: isSheet))
        .accessibilityLabel("Values")
        .task(id: ReferrersLoad(grid: ObjectIdentifier(grid), row: focus.row, cells: cells, dataVersion: session.dataVersion)) {
            await loadReferrers()
        }
    }

    /// Lists the keys that refer to this table, then counts each one's rows for the focused row.
    private func loadReferrers() async {
        let keys = await session.incomingForeignKeys(of: grid)
        guard !Task.isCancelled else { return }
        referrers = keys.map { DatabaseSession.Referrers(key: $0, count: .counting) }
        guard let cells else { return }
        for (index, key) in keys.enumerated() {
            let count = await session.countReferrers(key, grid: grid, cells: cells)
            guard !Task.isCancelled else { return }
            referrers[index].count = count
        }
    }

    private var selection: Binding<Int?> {
        Binding(
            get: { focus.column },
            set: { column in
                if let column { grid.focusColumn(column) }
            }
        )
    }

    private func field(_ index: Int) -> some View {
        let column = grid.columns[index]
        let cell = cells.flatMap { index < $0.count ? $0[index] : nil }
        return VStack(alignment: .leading, spacing: 2) {
            fieldLine(index, column: column, cell: cell)
            if column.foreignKeyTarget != nil {
                ReferenceLabel(session: session, grid: grid, cells: cells, column: index)
                    .font(.caption)
                    .padding(.leading, 22)
            }
        }
    }

    private func fieldLine(_ index: Int, column: GridColumn, cell: Cell?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: cell.map { StorageBadge.symbolName(for: $0.storageClass) } ?? "circle.dotted")
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .help(cell?.storageClass.rawValue ?? "")
                .accessibilityHidden(true)
            Text(column.title)
                .lineLimit(1)
                .help(column.title == column.name ? "" : column.name)
            Spacer(minLength: 8)
            if let cell {
                preview(cell, column: column)
            }
            if column.foreignKeyTarget != nil {
                Button {
                    session.followForeignKey(grid: grid, row: focus.row, column: index)
                } label: {
                    Image(systemName: "arrow.right.circle")
                }
                .buttonStyle(.borderless)
                .disabled(cell?.value.isNull == true)
                .help("Open the referenced row in \(column.foreignKeyTarget ?? "")")
                .accessibilityLabel("Open referenced row")
            }
        }
    }

    @ViewBuilder private func preview(_ cell: Cell, column: GridColumn) -> some View {
        switch cell.value.storage {
        case .null:
            Text("NULL")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.tertiary)
        case .string(let string):
            Text(string.isEmpty ? "Empty" : CellFormatter.singleLine(string, truncated: cell.isTruncated))
                .foregroundStyle(string.isEmpty ? .tertiary : .secondary)
                .lineLimit(1)
        case .blob:
            Text(CellFormatter.content(for: cell, column: column).text)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        default:
            // A Core Data date or entity number shows as the grid shows it.
            Text(column.display == .value ? cell.value.plainText : CellFormatter.content(for: cell, column: column).text)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

/// One foreign key that refers to the focused row: its table and columns, how many rows refer to
/// the row through it, and a button that shows them.
private struct ReferrersRow: View {
    var session: DatabaseSession
    var grid: GridModel
    var row: Int
    var referrers: DatabaseSession.Referrers

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.turn.up.left")
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(session.name(of: referrers.key))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(referrers.key.name)
            Spacer(minLength: 8)
            count
            Button {
                session.showReferrers(referrers.key, grid: grid, row: row)
            } label: {
                Image(systemName: "arrow.right.circle")
            }
            .buttonStyle(.borderless)
            .disabled(referrers.count == .rows(0, more: false) || referrers.count == .nullKey)
            .help("Show the rows in \(referrers.key.table.name) that refer to this row")
            .accessibilityLabel("Show rows in \(referrers.key.table.name)")
        }
    }

    @ViewBuilder private var count: some View {
        switch referrers.count {
        case .counting:
            ProgressView().controlSize(.mini)
        case .rows(let rows, let more):
            Text(rows == 0 ? "None" : more ? "\(rows.formatted())+ rows" : rows == 1 ? "1 row" : "\(rows.formatted()) rows")
                .monospacedDigit()
                .foregroundStyle(rows == 0 ? .tertiary : .secondary)
        case .notCounted(let reason):
            Text("Not counted")
                .foregroundStyle(.tertiary)
                .help(reason)
        case .nullKey:
            Text("None")
                .foregroundStyle(.tertiary)
                .help("This row’s key is NULL, so no row refers to it")
        }
    }
}
