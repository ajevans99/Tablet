import SQLiteCore
import SwiftUI

extension FocusedValues {
    /// The database in the key window.
    @Entry var session: DatabaseSession?
}

struct TabletCommands: Commands {
    @FocusedValue(\.session) private var session

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            Section {
                Button("Data") { session?.detailMode = .data }
                    .keyboardShortcut("1")
                Button("Structure") { session?.detailMode = .structure }
                    .keyboardShortcut("2")
            }
            .disabled(session == nil)
        }
        CommandGroup(after: .textEditing) {
            Section {
                Button("Filter Rows…") { session?.focusFilter() }
                    .keyboardShortcut("f")
                    .disabled(session?.grid == nil)
                Button("Clear Filters") { session?.filterBar.clear() }
                    .disabled(session?.grid?.spec.filters.isEmpty ?? true)
            }
        }
    }
}
