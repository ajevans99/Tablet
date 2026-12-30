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
        if isSheet {
            VStack(alignment: .leading, spacing: 10) {
                heading.padding(.horizontal, ValueCard.inset)
                VStack(alignment: .leading, spacing: 0) {
                    content
                    if let target = column.foreignKeyTarget, mayReferToRow {
                        Button(action: followForeignKey) {
                            CardRow(systemImage: "arrow.right.circle") {
                                ReferenceLabel(
                                    session: session, grid: grid, cells: row.value, column: focus.column, emphasizesName: true, fallback: target
                                )
                                .lineLimit(2)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens the referenced row")
                    }
                }
                .modifier(ValueCard())
            }
            .padding(.horizontal, ValueCard.margin)
            .padding(.top, 12)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                heading
                content
            }
            .padding(12)
        }
    }

    /// The column and how its value is stored and, in a sheet, the choice of how to show it: beside
    /// them if there's room.
    @ViewBuilder private var heading: some View {
        if isSheet {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    columnSummary
                    modePicker.fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    columnSummary
                    modePicker
                }
            }
        } else {
            columnSummary
        }
    }

    @ViewBuilder private var modePicker: some View {
        if let modes = value.value?.modes, modes.count > 1 {
            ValueModePicker(modes: modes, chosenMode: $chosenMode)
        }
    }

    private var columnSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            ColumnTitle(column: column, showsOpen: !isSheet, refersToNothing: !mayReferToRow, followForeignKey: followForeignKey)
            HStack(spacing: 6) {
                if let cell {
                    let storageClass = cell.storageClass
                    // A TEXT column holding text would otherwise read "TEXT TEXT".
                    if !declares(storageClass) {
                        Text(column.declaredType.isEmpty ? "No declared type, stored as" : "\(column.declaredType), stored as")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    StorageBadge(storageClass: storageClass)
                    if let size = sizeDescription(cell) {
                        Text(size).font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(column.declaredType.isEmpty ? String(localized: "No declared type") : column.declaredType)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            if column.foreignKeyTarget != nil, !isSheet, mayReferToRow {
                ReferenceLabel(session: session, grid: grid, cells: row.value, column: focus.column)
                    .font(.callout)
                    .lineLimit(1)
            }
            if let note = value.value?.affinityNote, loadedValue?.column == focus.column {
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .symbolRenderingMode(.multicolor)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch value {
        case .loading:
            DelayedProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: isSheet ? ValueCard.rowHeight : 60)
        case .gone:
            Text("This row no longer exists.").foregroundStyle(.secondary).modifier(CardPadding(isOn: isSheet))
        case .failed(let message):
            Text(message).foregroundStyle(.secondary).textSelection(.enabled).modifier(CardPadding(isOn: isSheet))
        case .loaded(let inspected):
            // One view per cell, so moving to another cell crossfades from the last value.
            ZStack(alignment: .topLeading) {
                ValueViewer(value: inspected, chosenMode: $chosenMode, isInCard: isSheet) {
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

    /// The focused cell. Until its whole value loads, it's the row's, so that the column is never
    /// described with the last one's value.
    private var cell: Cell? {
        if !isValueStale, let cell = value.value?.cell { return cell }
        return row.value.flatMap { focus.column < $0.count ? $0[focus.column] : nil }
    }

    /// Whether a foreign key's value can refer to a row: not if it's NULL, or its own row is gone.
    private var mayReferToRow: Bool {
        if case .gone = value { return false }
        return cell?.value.isNull != true
    }

    private func followForeignKey() {
        session.followForeignKey(grid: grid, row: focus.row, column: focus.column)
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

/// A symbol beside a name. They're all as wide as the widest, so the names line up.
private struct FieldIcon: View {
    #if os(macOS)
    static let width: CGFloat = 16
    #else
    static let width: CGFloat = 24
    #endif

    var name: String
    @ScaledMetric(relativeTo: .body) private var width = Self.width

    var body: some View {
        Image(systemName: name)
            .foregroundStyle(.secondary)
            .frame(width: width)
            .accessibilityHidden(true)
    }
}

private struct PrimaryKeySymbol: View {
    var body: some View {
        Image(systemName: "key.fill")
            .foregroundStyle(.orange)
            .imageScale(.small)
            .help("Primary key")
            .accessibilityLabel("Primary key")
    }
}

private struct ColumnTitle: View {
    var column: GridColumn
    /// Whether a foreign key has an Open button. In a sheet, a row of the value's card opens it.
    var showsOpen: Bool
    /// A NULL foreign key refers to no row, so there's nothing to open.
    var refersToNothing: Bool
    var followForeignKey: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            FieldIcon(name: ColumnHeader.symbolName(for: column.presentation))
            Text(column.title)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            if column.isPrimaryKey { PrimaryKeySymbol() }
            Spacer(minLength: 4)
            if showsOpen, let target = column.foreignKeyTarget {
                Button("Open", systemImage: "arrow.right.circle", action: followForeignKey)
                    .labelStyle(.titleAndIcon)
                    .labelIconToTitleSpacing(4)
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
    /// Whether the referenced row's name stands out from the rest.
    var emphasizesName = false
    /// What to say when there's no telling what the value refers to.
    var fallback = ""
    @State private var reference: DatabaseSession.Reference?
    @State private var isLoading = true
    /// What ``reference`` was last loaded for.
    @State private var lastLoad: Load?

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
                    if let label {
                        Text("\(emphasizesName ? Text(label).foregroundStyle(.primary) : Text(label)) in \(table)")
                    } else {
                        Text("A row in \(table)")
                    }
                } icon: {
                    Image(systemName: "arrow.turn.down.right")
                }
                .foregroundStyle(.secondary)
                .help("The row this value refers to")
            case .missing(let table)?:
                Label("No row in \(table) has this value", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .symbolRenderingMode(.multicolor)
            case nil:
                // While loading, holds the line's place, so nothing below it moves.
                if isLoading || !fallback.isEmpty { Text(isLoading ? " " : fallback).foregroundStyle(.secondary) }
            }
        }
        .labelStyle(ReferenceLabelStyle())
        .task(id: load) { await loadReference() }
    }

    /// Loads the label. The last row's stays until then, so stepping through rows doesn't make it
    /// blink, unless that takes long enough to mislead. Another column's goes at once.
    private func loadReference() async {
        let load = load
        let isSameColumn = lastLoad?.grid == load.grid && lastLoad?.column == load.column
        lastLoad = load
        if !isSameColumn || cells == nil { clear() }
        guard let cells else { return }
        let clearing = Task {
            guard (try? await Task.sleep(for: .milliseconds(150))) != nil, !Task.isCancelled, lastLoad == load else { return }
            clear()
        }
        defer { clearing.cancel() }
        let loaded = await session.reference(grid: grid, cells: cells, column: column)
        guard !Task.isCancelled else { return }
        reference = loaded
        isLoading = false
    }

    private func clear() {
        reference = nil
        isLoading = true
    }
}

/// A label with its symbol close by. In a list, the system's leaves room for a column of icons.
private struct ReferenceLabelStyle: LabelStyle {
    func makeBody(configuration: LabelStyleConfiguration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            configuration.icon.imageScale(.small)
            configuration.title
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
    @ScaledMetric(relativeTo: .body) private var iconWidth = FieldIcon.width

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
            if column.foreignKeyTarget != nil, cell?.value.isNull != true {
                ReferenceLabel(session: session, grid: grid, cells: cells, column: index)
                    .font(.caption)
                    .lineLimit(1)
                    .padding(.leading, iconWidth + 6)
            }
        }
    }

    private func fieldLine(_ index: Int, column: GridColumn, cell: Cell?) -> some View {
        HStack(spacing: 6) {
            FieldIcon(name: cell.map { StorageBadge.symbolName(for: $0.storageClass) } ?? "circle.dotted")
                .help(cell?.storageClass.rawValue ?? "")
            Text(column.title)
                .lineLimit(1)
                .help(column.title == column.name ? "" : column.name)
            if column.isPrimaryKey { PrimaryKeySymbol() }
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
            Text(string.isEmpty ? String(localized: "Empty") : CellFormatter.singleLine(string, truncated: cell.isTruncated))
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
            FieldIcon(name: "arrow.turn.up.left")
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
            Text(
                rows == 0
                    ? String(localized: "None")
                    : more
                        ? String(localized: "\(rows.formatted())+ rows")
                        : rows == 1 ? String(localized: "1 row") : String(localized: "\(rows.formatted()) rows")
            )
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
