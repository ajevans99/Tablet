import SQLiteCore
import SwiftUI

struct SidebarView: View {
    @Bindable var session: DatabaseSession
    @State private var filter = ""

    var body: some View {
        List(selection: $session.selection) {
            section("Tables", items: session.schema.tables, systemImage: "tablecells")
            section("Views", items: session.schema.views, systemImage: "eye")
            section("System", items: session.schema.system, systemImage: "gearshape")
        }
        .listStyle(.sidebar)
        .searchable(text: $filter, placement: .sidebar, prompt: "Filter")
        .overlay {
            if session.schema.all.isEmpty {
                ContentUnavailableView("No Tables", systemImage: "tablecells", description: Text("This database is empty."))
            } else if !filter.isEmpty, filtered(session.schema.all).isEmpty {
                ContentUnavailableView.search(text: filter)
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, items: [TableSummary], systemImage: String) -> some View {
        let shown = filtered(items)
        if !shown.isEmpty {
            Section(title) {
                ForEach(shown) { table in
                    SidebarRow(table: table, systemImage: icon(for: table, default: systemImage), count: session.rowCountBadges[table.id])
                        .tag(table.id)
                }
            }
        }
    }

    private func filtered(_ items: [TableSummary]) -> [TableSummary] {
        filter.isEmpty ? items : items.filter { $0.name.localizedStandardContains(filter) }
    }

    private func icon(for table: TableSummary, default systemImage: String) -> String {
        if table.kind == .virtual { return "square.stack.3d.up" }
        return systemImage
    }
}

private struct SidebarRow: View {
    var table: TableSummary
    var systemImage: String
    var count: RowCount?

    var body: some View {
        Label(table.name, systemImage: systemImage)
            .lineLimit(1)
            .truncationMode(.middle)
            .badge(badge)
            .help(help)
    }

    private var badge: Text? {
        guard let count, let value = count.value else { return nil }
        let text = value.formatted(.number.notation(.compactName))
        return Text(count.isExact ? text : "≈\(text)")
            .monospacedDigit()
    }

    private var help: String {
        var parts = [table.name]
        if table.isWithoutRowID { parts.append("WITHOUT ROWID") }
        if table.isStrict { parts.append("STRICT") }
        if let value = count?.value {
            parts.append(count?.isExact == true ? "\(value.formatted()) rows" : "about \(value.formatted()) rows (estimated)")
        }
        return parts.joined(separator: " · ")
    }
}
