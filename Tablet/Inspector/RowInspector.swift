import GRDB
import SQLiteCore
import SwiftUI

/// The focused cell in detail, above a list of every value in its row.
struct RowInspector: View {
    var session: DatabaseSession
    var grid: GridModel
    var focus: GridModel.Focus

    @State private var row: Loadable<[Cell]> = .loading
    @State private var value: Loadable<InspectedValue> = .loading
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
            RowHeader(grid: grid, focus: focus)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            Divider()
            valueSection
            Divider()
            RowFields(session: session, grid: grid, focus: focus, cells: row.value)
                .frame(maxHeight: .infinity)
        }
        .task(id: rowRequest) { await loadRow() }
        .task(id: ValueLoad(request: valueRequest, whole: wholeValueRequest == valueRequest)) {
            await loadValue(whole: wholeValueRequest == valueRequest)
        }
    }

    @ViewBuilder private var valueSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            ColumnTitle(column: column) {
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
            if let note = value.value?.affinityNote {
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .symbolRenderingMode(.multicolor)
            }
            switch value {
            case .loading:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 60)
            case .gone:
                Text("This row no longer exists.").foregroundStyle(.secondary)
            case .failed(let message):
                Text(message).foregroundStyle(.secondary).textSelection(.enabled)
            case .loaded(let inspected):
                ValueViewer(value: inspected) {
                    wholeValueRequest = valueRequest
                }
                .id(focus.column)
            }
        }
        .padding(12)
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
        guard let locator = focus.locator else {
            value = .loading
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
                value = .gone
                return
            }
            if InspectedValue.wantsWholeBlob(cell),
                let whole = try await database.fetchCell(query, column: column.name, at: locator)
            {
                cell = whole
            }
            let inspected = await InspectedValue.analyze(cell, column: column)
            try Task.checkCancellation()
            value = .loaded(inspected)
        } catch is CancellationError {
        } catch {
            value = .failed(error.localizedDescription)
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
                Text("Row \((focus.row + 1).formatted())")
                    .font(.headline)
                if let key = keyDescription {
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

    private var keyDescription: String? {
        switch focus.locator {
        case .key(let values)?:
            let names = grid.query.rowKey.columns
            if case .rowid = grid.query.rowKey, let alias = grid.description.rowIDAliasColumn {
                return "\(alias) = \(values.first?.plainText ?? "?")"
            }
            return zip(names, values).map { "\($0) = \($1.plainText)" }.joined(separator: ", ")
        case .position?:
            return "No row key; found by position"
        case nil:
            return nil
        }
    }
}

private struct ColumnTitle: View {
    var column: GridColumn
    var followForeignKey: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: ColumnHeader.symbolName(for: column.presentation))
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(column.name)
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
                    .help("Open the row in \(target) that this value refers to (⌘-click in the grid)")
            }
        }
    }
}

struct StorageBadge: View {
    var storageClass: StorageClass

    var body: some View {
        Text(storageClass.rawValue)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(tint.opacity(0.14), in: .capsule)
            .help("Storage class: how SQLite stored this value")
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

/// Every value in the focused row; selecting one focuses that column.
private struct RowFields: View {
    var session: DatabaseSession
    var grid: GridModel
    var focus: GridModel.Focus
    var cells: [Cell]?

    var body: some View {
        List(selection: selection) {
            Section("Values") {
                ForEach(grid.columns.indices, id: \.self) { index in
                    field(index)
                        .tag(index)
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .accessibilityLabel("Values")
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
        return HStack(spacing: 6) {
            Image(systemName: cell.map { StorageBadge.symbolName(for: $0.storageClass) } ?? "circle.dotted")
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .help(cell?.storageClass.rawValue ?? "")
                .accessibilityHidden(true)
            Text(column.name)
                .lineLimit(1)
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
                .help("Open the row in \(column.foreignKeyTarget ?? "") that this value refers to")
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
            Text(cell.value.plainText)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
