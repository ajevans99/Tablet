import SQLiteCore
import SwiftUI

/// The Structure tab: a table's columns, indexes, foreign keys, triggers and definition.
struct StructureView: View {
    var session: DatabaseSession

    var body: some View {
        Group {
            if let structure = session.structure {
                ScrollView {
                    StructurePage(structure: structure, session: session)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 20)
                        .frame(maxWidth: 980, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let error = session.structureError {
                ContentUnavailableView {
                    Label("Couldn’t Read the Structure", systemImage: "exclamationmark.triangle")
                        .symbolEffectOnAppear(.wiggle)
                } description: {
                    Text(error)
                }
            } else if session.selection == nil {
                ContentUnavailableView("No Table Selected", systemImage: "tablecells", description: Text("Select a table in the sidebar."))
            } else {
                DelayedProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private struct StructurePage: View {
    var structure: TableStructure
    var session: DatabaseSession

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            header
            if let unavailable = structure.unavailable {
                UnavailableNotice(error: unavailable, module: structure.module)
            }
            if let table = structure.table {
                StructureSection("Columns", count: table.columns.count) {
                    ColumnsGrid(table: table, coreData: session.coreData?.table(for: table.summary))
                }
                if !table.indexes.isEmpty {
                    StructureSection("Indexes", count: table.indexes.count) {
                        IndexesGrid(indexes: table.indexes)
                    }
                }
                if !table.foreignKeys.isEmpty {
                    StructureSection("Foreign Keys", count: table.foreignKeys.count) {
                        ForeignKeysGrid(foreignKeys: table.foreignKeys, session: session)
                    }
                }
            }
            if !structure.referencedBy.isEmpty {
                StructureSection("Referenced By", count: structure.referencedBy.count) {
                    ReferencedByGrid(keys: structure.referencedBy, session: session)
                }
            }
            if !structure.triggers.isEmpty {
                StructureSection("Triggers", count: structure.triggers.count) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(structure.triggers) { trigger in
                            CodeBlock(sql: trigger.sql, caption: trigger.name)
                        }
                    }
                }
            }
            if let sql = structure.sql {
                StructureSection("Definition") {
                    CodeBlock(sql: sql)
                }
            }
        }
        .textSelection(.enabled)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(structure.summary.name)
                .font(.title2.weight(.semibold))
            HStack(spacing: 6) {
                ForEach(badges, id: \.self) { badge in
                    Text(badge)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: .capsule)
                }
                if let rowKey {
                    Text(rowKey)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let coreDataNote {
                Text(coreDataNote)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// What the table holds in its store's Core Data model.
    private var coreDataNote: String? {
        guard let store = session.coreData, let table = store.table(for: structure.summary) else { return nil }
        let entities = table.entities.compactMap { store.entities[$0]?.name }
        switch table.kind {
        case .entity:
            guard let root = entities.first else { return nil }
            let subentities = entities.dropFirst()
            return subentities.isEmpty
                ? "Rows of the Core Data entity \(root)"
                : "Rows of the Core Data entity \(root) and its subentities \(subentities.formatted(.list(type: .and)))"
        case .join:
            return "Pairs of the Core Data many-to-many relationship \(table.title)"
        case .system:
            return "Internal Core Data table"
        }
    }

    private var badges: [String] {
        let summary = structure.summary
        var badges: [String] =
            switch summary.kind {
            case .table: ["Table"]
            case .view: ["View"]
            case .virtual: ["Virtual table"]
            case .shadow: ["Shadow table"]
            case .query: ["Query"]
            }
        if let module = structure.module { badges.append(module) }
        if summary.isWithoutRowID { badges.append("WITHOUT ROWID") }
        if summary.isStrict { badges.append("STRICT") }
        if summary.isSystem, summary.kind != .shadow { badges.append("System") }
        return badges
    }

    private var rowKey: String? {
        guard let table = structure.table else { return nil }
        switch table.rowKey {
        case .rowid: return table.rowIDAliasColumn.map { "Rows keyed by \($0) (the rowid)" } ?? "Rows keyed by rowid"
        case .primaryKey(let columns): return "Rows keyed by " + columns.joined(separator: ", ")
        case .none: return table.summary.kind == .view ? nil : "No stable row key"
        }
    }
}

/// Explains why a table's columns can't be shown, most often a module macOS's SQLite lacks.
private struct UnavailableNotice: View {
    var error: SQLiteCoreError
    var module: String?

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "puzzlepiece.extension")
                .foregroundStyle(.orange)
                .font(.title2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.08), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.orange.opacity(0.3)))
    }

    private var title: String {
        if case .missingModule(let name) = error { return String(localized: "Needs the “\(name)” module") }
        return String(localized: "SQLite can’t read this table’s columns")
    }

    private var detail: String {
        if case .missingModule(let name) = error {
            return String(
                localized:
                    "This virtual table uses the \(name) module, which the version of SQLite in macOS doesn’t include, so Tablet can’t read its rows. Its definition appears below."
            )
        }
        return DisplayError.text(error)
    }
}

private struct StructureSection<Content: View>: View {
    var title: LocalizedStringKey
    var count: Int?
    @ViewBuilder var content: Content

    init(_ title: LocalizedStringKey, count: Int? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.count = count
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title).font(.headline)
                if let count {
                    Text(count.formatted())
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

/// A light, hairline-ruled table that fits inside a scrolling page (unlike `Table`).
private struct RuledGrid<Row: Identifiable, Cells: View>: View {
    var headers: [String]
    var rows: [Row]
    /// One sentence per row for VoiceOver, which otherwise reads the grid as loose words. Leave it
    /// out when rows contain controls, which synthesized elements would hide.
    var accessibilityRow: ((Row) -> String)?
    @ViewBuilder var cells: (Row) -> Cells

    @ViewBuilder var body: some View {
        if let accessibilityRow {
            fittedGrid
                .accessibilityElement(children: .contain)
                .accessibilityChildren {
                    ForEach(rows) { row in Text(accessibilityRow(row)) }
                }
        } else {
            fittedGrid
        }
    }

    /// On a phone, a grid too wide for the screen scrolls sideways rather than hyphenating names.
    @ViewBuilder private var fittedGrid: some View {
        #if os(macOS)
        grid
        #else
        ViewThatFits(in: .horizontal) {
            grid
            ScrollView(.horizontal) {
                grid.fixedSize(horizontal: true, vertical: false)
            }
        }
        #endif
    }

    private var grid: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 0) {
            GridRow {
                ForEach(headers, id: \.self) { header in
                    Text(header)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 6)
            ForEach(rows) { row in
                Divider()
                GridRow { cells(row) }
                    .padding(.vertical, 6)
            }
        }
    }
}

private struct ColumnsGrid: View {
    var table: TableDescription
    /// The table's place in a Core Data model, whose property names show beside the columns.
    var coreData: CoreDataStore.Table?

    var body: some View {
        RuledGrid(headers: ["Name", "Type", "Constraints", "Default"], rows: table.columns, accessibilityRow: summary) { column in
            HStack(spacing: 6) {
                Image(systemName: ColumnHeader.symbolName(for: column.presentation))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(column.name).fontWeight(column.primaryKeyPosition > 0 ? .semibold : .regular)
                if let property = propertyName(of: column) {
                    Text(property)
                        .foregroundStyle(.secondary)
                        .help("The Core Data property stored in \(column.name)")
                }
            }
            Text(column.declaredType.isEmpty ? "—" : column.declaredType)
                .font(.body.monospaced())
                .foregroundStyle(column.declaredType.isEmpty ? .tertiary : .secondary)
            ConstraintBadges(badges: constraints(for: column))
                .gridColumnAlignment(.leading)
            Text(column.defaultValueSQL ?? "")
                .font(.body.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    /// `firstName`, or `Novel.edition` in a table several entities share; `nil` when the model
    /// doesn't name the column.
    private func propertyName(of column: ColumnInfo) -> String? {
        guard let coreData, let property = coreData.columns[column.name], property.name != column.name else { return nil }
        guard coreData.entities.count > 1, let entity = property.entity else { return property.name }
        return "\(entity).\(property.name)"
    }

    private func summary(_ column: ColumnInfo) -> String {
        var parts = [column.name, column.declaredType.isEmpty ? "no declared type" : column.declaredType]
        if let property = propertyName(of: column) { parts.insert("Core Data property \(property)", at: 1) }
        parts += constraints(for: column).map { $0.spokenText ?? $0.text }
        if let defaultValue = column.defaultValueSQL { parts.append("default \(defaultValue)") }
        return parts.joined(separator: ", ")
    }

    private func constraints(for column: ColumnInfo) -> [ConstraintBadges.Badge] {
        var badges: [ConstraintBadges.Badge] = []
        if column.primaryKeyPosition > 0 {
            let composite = table.columns.filter { $0.primaryKeyPosition > 0 }.count > 1
            badges.append(.init(text: composite ? "PRIMARY KEY \(column.primaryKeyPosition)" : "PRIMARY KEY", systemImage: "key.fill", tint: .orange))
        }
        if column.isNotNull { badges.append(.init(text: "NOT NULL")) }
        let isUnique = table.indexes.contains { $0.isUnique && !$0.isPartial && $0.origin != "pk" && $0.columns == [column.name] }
        if isUnique { badges.append(.init(text: "UNIQUE")) }
        switch column.hidden {
        case 1: badges.append(.init(text: "HIDDEN", systemImage: "eye.slash"))
        case 2: badges.append(.init(text: "GENERATED", systemImage: "function"))
        case 3: badges.append(.init(text: "GENERATED STORED", systemImage: "function"))
        default: break
        }
        for fk in table.foreignKeys where fk.originColumns.contains(column.name) {
            badges.append(
                .init(
                    text: fk.destinationTable, systemImage: "arrow.right", tint: .accentColor,
                    spokenText: "references \(fk.destinationTable)"
                )
            )
        }
        return badges
    }
}

private struct ConstraintBadges: View {
    struct Badge: Hashable {
        var text: String
        var systemImage: String?
        var tint: Color = .secondary
        /// What VoiceOver says, when the text alone relies on the icon.
        var spokenText: String?
    }

    var badges: [Badge]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(badges, id: \.self) { badge in
                HStack(spacing: 3) {
                    if let systemImage = badge.systemImage {
                        Image(systemName: systemImage).imageScale(.small)
                    }
                    Text(badge.text)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(badge.tint)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(badge.tint.opacity(0.12), in: .capsule)
            }
        }
    }
}

private struct IndexesGrid: View {
    var indexes: [IndexInfo]

    var body: some View {
        RuledGrid(headers: ["Name", "Columns", "Kind"], rows: indexes, accessibilityRow: summary) { index in
            Text(index.name)
                .help(index.sql ?? "Created by SQLite for a \(index.origin == "pk" ? "PRIMARY KEY" : "UNIQUE") constraint")
            Text(index.columns.joined(separator: ", "))
                .font(.body.monospaced())
                .foregroundStyle(.secondary)
            Text(kind(index))
                .foregroundStyle(.secondary)
        }
    }

    private func summary(_ index: IndexInfo) -> String {
        "\(index.name), on \(index.columns.joined(separator: ", ")), \(kind(index))"
    }

    private func kind(_ index: IndexInfo) -> String {
        var parts: [String] = []
        if index.isUnique { parts.append("Unique") }
        if index.isPartial { parts.append("Partial") }
        switch index.origin {
        case "pk": parts.append("for PRIMARY KEY")
        case "u": parts.append("for UNIQUE constraint")
        default: break
        }
        return parts.isEmpty ? "Index" : parts.joined(separator: ", ")
    }
}

private struct ForeignKeysGrid: View {
    var foreignKeys: [ForeignKeyInfo]
    var session: DatabaseSession

    var body: some View {
        RuledGrid(headers: ["Columns", "References", "On Update", "On Delete"], rows: foreignKeys) { fk in
            Text(fk.originColumns.joined(separator: ", "))
                .font(.body.monospaced())
            Button {
                session.select(tableNamed: fk.destinationTable)
            } label: {
                Text("\(fk.destinationTable) (\(fk.destinationColumns.map { $0 ?? "primary key" }.joined(separator: ", ")))")
                    .font(.body.monospaced())
            }
            .linkButtonStyle()
            .disabled(session.summary(named: fk.destinationTable) == nil)
            .help("Show \(fk.destinationTable)")
            keyActions(fk)
        }
    }
}

/// The foreign keys in other tables (or this one) that refer to this table.
private struct ReferencedByGrid: View {
    var keys: [IncomingForeignKey]
    var session: DatabaseSession

    var body: some View {
        RuledGrid(headers: ["Table", "Columns", "References", "On Update", "On Delete"], rows: keys) { incoming in
            Button {
                session.select(tableNamed: incoming.table.name)
            } label: {
                Text(incoming.table.name)
                    .font(.body.monospaced())
            }
            .linkButtonStyle()
            .disabled(session.summary(named: incoming.table.name) == nil)
            .help("Show \(incoming.table.name)")
            Text(incoming.key.originColumns.joined(separator: ", "))
                .font(.body.monospaced())
            Text(incoming.key.destinationColumns.map { $0 ?? "primary key" }.joined(separator: ", "))
                .font(.body.monospaced())
                .foregroundStyle(.secondary)
            keyActions(incoming.key)
        }
    }
}

/// A key's On Update and On Delete cells. A Core Data relationship has neither: Core Data, not
/// SQLite, keeps it.
@ViewBuilder private func keyActions(_ key: ForeignKeyInfo) -> some View {
    if key.isFromCoreDataModel {
        Text("Core Data model")
            .foregroundStyle(.secondary)
            .help("A relationship from the store’s Core Data model. SQLite doesn’t enforce it.")
        Text("—").foregroundStyle(.tertiary)
    } else {
        Text(key.onUpdate).foregroundStyle(.secondary)
        Text(key.onDelete).foregroundStyle(.secondary)
    }
}

/// Syntax-highlighted SQL in a rounded box, with a Copy button.
struct CodeBlock: View {
    var sql: String
    var caption: String?
    @State private var copied = false
    @State private var copies = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let caption {
                Text(caption).font(.subheadline.weight(.medium))
            }
            Text(SQLHighlighter.highlight(sql))
                .font(.system(.callout, design: .monospaced))
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.background.secondary, in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                .overlay(alignment: .topTrailing) {
                    Button(copied ? String(localized: "Copied") : String(localized: "Copy"), systemImage: copied ? "checkmark" : "doc.on.doc") {
                        Platform.copy(sql)
                        copies += 1
                    }
                    .contentTransition(.symbolEffect(.replace))
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .padding(8)
                    .help("Copy SQL")
                }
        }
        .onChange(of: sql) { copied = false }
        .task(id: copies) {
            guard copies > 0 else { return }
            withAnimation(.snappy(duration: 0.2)) { copied = true }
            guard (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            withAnimation(.snappy(duration: 0.3)) { copied = false }
        }
    }
}
