import SQLiteCore
import SwiftUI

struct SidebarView: View {
    @Bindable var session: DatabaseSession
    /// Whether the window is compact, where the sidebar is a screen of its own. The size class here
    /// is the sidebar's, which is compact in any window.
    var isCompact = false
    @State private var filter = ""
    @State private var renaming: QueryEditor.ID?
    @State private var deleting: QueryEditor?

    var body: some View {
        List(selection: $session[sidebarSelectionIsCompact: isCompact]) {
            if let coreData = session.coreData {
                // A Core Data store: its entities by name, then join tables, then any others.
                let kinds = Dictionary(grouping: session.schema.tables) { coreData.table(for: $0)?.kind }
                section("Entities", items: byTitle(kinds[.entity] ?? []), systemImage: "cube")
                section("Join Tables", items: byTitle(kinds[.join] ?? []), systemImage: "arrow.left.arrow.right")
                section("Tables", items: kinds[nil] ?? [], systemImage: "tablecells")
                section("Views", items: session.schema.views, systemImage: "eye")
                queriesSection
                section("System", items: (kinds[.system] ?? []) + session.schema.system, systemImage: "gearshape")
            } else {
                section("Tables", items: session.schema.tables, systemImage: "tablecells")
                section("Views", items: session.schema.views, systemImage: "eye")
                queriesSection
                section("System", items: session.schema.system, systemImage: "gearshape")
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            // There the rows, and the banner over them, are another screen.
            if isCompact { FileBanner(session: session) }
        }
        .searchable(text: $filter, placement: .sidebar, prompt: "Filter")
        .overlay {
            if session.schema.all.isEmpty, session.queries.isEmpty {
                ContentUnavailableView("No Tables", systemImage: "tablecells", description: Text("This database is empty."))
            } else if !filter.isEmpty, filtered(session.schema.all).isEmpty, filteredQueries.isEmpty {
                ContentUnavailableView.search(text: filter)
            }
        }
        #if os(macOS)
        .onDeleteCommand {
            if let query = session.activeQuery { deleting = query }
        }
        #endif
        .confirmationDialog(
            "Delete “\(deleting?.name ?? "")”?",
            isPresented: Binding {
                deleting != nil
            } set: {
                if !$0 { deleting = nil }
            },
            presenting: deleting
        ) { query in
            Button("Delete", role: .destructive) {
                session.deleteQuery(query.id)
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { _ in
            Text("This deletes the query’s SQL. Statements it ran stay in History.")
        }
    }

    @ViewBuilder
    private func section(_ title: String, items: [TableSummary], systemImage: String) -> some View {
        let shown = filtered(items)
        if !shown.isEmpty {
            Section(title) {
                ForEach(shown) { table in
                    SidebarRow(
                        table: table, title: self.title(of: table), systemImage: icon(for: table, default: systemImage),
                        count: session.rowCountBadges[table.id]
                    )
                    .tag(DatabaseSession.SidebarItem.table(table.id))
                    .contextMenu {
                        Button("New Query") {
                            session.newQuery(sql: "SELECT * FROM \(SQLCompletionCatalog.identifier(table.name))\n")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var queriesSection: some View {
        if filter.isEmpty || !filteredQueries.isEmpty {
            Section("Queries") {
                ForEach(filteredQueries) { query in
                    QueryRow(query: query, isRenaming: renaming == query.id) {
                        if query.name.trimmingCharacters(in: .whitespaces).isEmpty { query.name = "Untitled Query" }
                        renaming = nil
                    }
                    .tag(DatabaseSession.SidebarItem.query(query.id))
                    .contextMenu {
                        Button("Rename") { renaming = query.id }
                        Button("Duplicate") { session.duplicateQuery(query.id) }
                        Divider()
                        Button("Delete…") { deleting = query }
                    }
                }
                if filter.isEmpty {
                    Button {
                        session.newQuery()
                    } label: {
                        #if os(macOS)
                        Label("New Query", systemImage: "plus")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        #else
                        Label {
                            Text("New Query").foregroundStyle(Color.primary)
                        } icon: {
                            Image(systemName: "plus").foregroundStyle(Color.secondary)
                        }
                        #endif
                    }
                    #if os(macOS)
                    // Elsewhere, the list's own style makes the whole row the button.
                    .buttonStyle(.plain)
                    #endif
                    .help("Write SQL to run against this database (⌥⌘N)")
                }
            }
        }
    }

    private var filteredQueries: [QueryEditor] {
        filter.isEmpty ? session.queries : session.queries.filter { $0.name.localizedStandardContains(filter) }
    }

    private func filtered(_ items: [TableSummary]) -> [TableSummary] {
        filter.isEmpty ? items : items.filter { $0.name.localizedStandardContains(filter) || title(of: $0).localizedStandardContains(filter) }
    }

    /// A Core Data table's entity name, or the table's name.
    private func title(of table: TableSummary) -> String {
        session.coreData?.title(of: table) ?? table.name
    }

    private func byTitle(_ tables: [TableSummary]) -> [TableSummary] {
        tables.sorted { title(of: $0).localizedStandardCompare(title(of: $1)) == .orderedAscending }
    }

    private func icon(for table: TableSummary, default systemImage: String) -> String {
        if table.kind == .virtual { return "square.stack.3d.up" }
        return systemImage
    }
}

private struct QueryRow: View {
    @Bindable var query: QueryEditor
    var isRenaming: Bool
    var endRenaming: () -> Void
    @FocusState private var nameFocused: Bool

    var body: some View {
        if isRenaming {
            TextField("Name", text: $query.name)
                .focused($nameFocused)
                .onSubmit(endRenaming)
                .onAppear { nameFocused = true }
                .onChange(of: nameFocused) { _, focused in
                    if !focused { endRenaming() }
                }
        } else {
            Label {
                Text(query.name)
            } icon: {
                ZStack {
                    if query.isRunning {
                        ProgressView().controlSize(.mini)
                            .transition(.opacity)
                    } else {
                        Image(systemName: "text.page")
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: query.isRunning)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .help(query.sql.isEmpty ? query.name : query.sql)
        }
    }
}

private struct SidebarRow: View {
    var table: TableSummary
    var title: String
    var systemImage: String
    var count: RowCount?

    var body: some View {
        Label(title, systemImage: systemImage)
            .lineLimit(1)
            .truncationMode(.middle)
            .badge(badge)
            .animation(.easeInOut(duration: 0.25), value: count)
            .help(help)
    }

    private var badge: Text? {
        guard let count, let value = count.value else { return nil }
        let text = value.formatted(.number.notation(.compactName))
        return Text(count.isExact ? text : "≈\(text)")
            .monospacedDigit()
    }

    private var help: String {
        var parts = [title == table.name ? table.name : "\(title) (\(table.name))"]
        if table.isWithoutRowID { parts.append("WITHOUT ROWID") }
        if table.isStrict { parts.append("STRICT") }
        if let value = count?.value {
            parts.append(count?.isExact == true ? "\(value.formatted()) rows" : "about \(value.formatted()) rows")
        }
        return parts.joined(separator: " · ")
    }
}
