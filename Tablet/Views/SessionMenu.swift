#if !os(macOS)
import SQLiteCore
import SwiftUI

/// The toolbar's More menu on iPhone, iPad and Apple Vision Pro: what the Mac's menu bar offers.
/// On iPad the same commands are also in the menu bar, with their keyboard shortcuts.
struct SessionMenu: View {
    @Bindable var session: DatabaseSession
    /// Whether the bar is too narrow for the Data, Structure and Diagram picker, and for a
    /// query's history, so that the menu has them.
    var isCompact = false

    var body: some View {
        Menu {
            // Rows of icons keep the menu short enough for iPhone without scrolling.
            if isCompact, session.activeQuery == nil {
                DetailModePicker(selection: $session.detailMode)
                    .pickerStyle(.palette)
            }
            ControlGroup {
                Button("Back", systemImage: "chevron.backward") { session.goBack() }
                    .disabled(!session.canGoBack)
                Button("Forward", systemImage: "chevron.forward") { session.goForward() }
                    .disabled(!session.canGoForward)
            }
            Section {
                Button("Jump To…", systemImage: "magnifyingglass") { session.showCommandPalette() }
                Button("New Query", systemImage: "plus.rectangle.on.rectangle") { session.newQuery() }
                if let query = session.activeQuery {
                    if isCompact { HistoryMenu(session: session, query: query) }
                    Button("Format SQL", systemImage: "text.alignleft") { query.format() }
                        .disabled(query.isBlank)
                }
            }
            Section {
                Menu("Copy", systemImage: "doc.on.doc") {
                    Button("Copy Rows") { session.copy(.rows) }
                    Button("Copy with Column Names") { session.copy(.rowsWithColumnNames) }
                    Button("Copy as JSON") { session.copy(.json) }
                    Button("Copy Cell Value") { session.copy(.cell) }
                }
                .disabled(session.grid?.focus == nil)
                Menu("Export Rows", systemImage: "square.and.arrow.up") {
                    ForEach(RowFormat.allCases, id: \.self) { format in
                        Button(format.rawValue.uppercased()) { session.exportRows(as: format) }
                    }
                }
                .disabled(session.grid == nil || session.isExporting)
                Button("Compare With…", systemImage: "arrow.left.arrow.right") {
                    session.isChoosingComparisonFile = true
                }
            }
            Section {
                Button("Settings", systemImage: "gear") { session.showsSettings = true }
            }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
    }
}
#endif
