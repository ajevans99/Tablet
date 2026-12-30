import SQLiteCore
import SwiftUI

#if os(macOS)
import AppKit
#endif

extension FocusedValues {
    /// The database in the key window.
    @Entry var session: DatabaseSession?
}

struct TabletCommands: Commands {
    @FocusedValue(\.session) private var session
    @AppStorage(GridAppearance.densityKey) private var density = GridDensity.regular
    @AppStorage(GridAppearance.alternatesRowsKey) private var alternatesRows = false
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some Commands {
        #if os(macOS)
        let _ = WelcomeWindow.register(openWindow)
        #endif
        // In the macOS 27 SDK `.saveItem` starts at Open Recent, so this lands just after Open….
        CommandGroup(before: .saveItem) {
            #if os(macOS)
            Button("Open in New Tab…") {
                TabOpener.shared.chooseDatabases(tabbingWith: NSApp.keyWindow)
            }
            .keyboardShortcut("t")
            Button("Open from Simulator…") { WelcomeWindow.show(.simulators) }
            #endif
            Button("Compare With…") {
                #if os(macOS)
                if let session { ComparisonWindow.chooseFile(comparingWith: session, openWindow: openWindow) }
                #else
                session?.isChoosingComparisonFile = true
                #endif
            }
            .disabled(session == nil)
        }
        CommandGroup(after: .pasteboard) {
            Section {
                Button("Copy with Column Names") { session?.copy(.rowsWithColumnNames) }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                Button("Copy as JSON") { session?.copy(.json) }
                Button("Copy Cell Value") { session?.copy(.cell) }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
            }
            .disabled(session?.grid?.focus == nil)
        }
        CommandGroup(after: .importExport) {
            Menu("Export Rows") {
                ForEach(RowFormat.allCases, id: \.self) { format in
                    Button("\(format.rawValue.uppercased())…") { session?.exportRows(as: format) }
                }
            }
            .disabled(session?.grid == nil || session?.isExporting == true)
        }
        CommandGroup(before: .sidebar) {
            Section {
                Button("Data") { session?.detailMode = .data }
                    .keyboardShortcut("1")
                Button("Structure") { session?.detailMode = .structure }
                    .keyboardShortcut("2")
                Button("Diagram") { session?.detailMode = .diagram }
                    .keyboardShortcut("3")
            }
            .disabled(session == nil || session?.activeQuery != nil)
        }
        CommandGroup(after: .sidebar) {
            Button(session?.showsInspector == true ? String(localized: "Hide Inspector") : String(localized: "Show Inspector")) {
                session?.showsInspector.toggle()
            }
            .keyboardShortcut("i", modifiers: [.command, .control])
            .disabled(session == nil)
            Section {
                Picker("Row Density", selection: $density) {
                    ForEach(GridDensity.allCases) { density in
                        Text(density.title).tag(density)
                    }
                }
                Toggle("Alternating Row Colors", isOn: $alternatesRows)
            }
        }
        CommandMenu("Go") {
            Button("Jump To…") { session?.showCommandPalette() }
                .keyboardShortcut("k")
                .disabled(session == nil)
            Divider()
            Button("Back") { session?.goBack() }
                .keyboardShortcut("[")
                .disabled(!(session?.canGoBack ?? false))
            Button("Forward") { session?.goForward() }
                .keyboardShortcut("]")
                .disabled(!(session?.canGoForward ?? false))
        }
        CommandMenu("Query") {
            Button("New Query") { session?.newQuery() }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(session == nil)
            Divider()
            Button("Run") { session?.runQuery() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(session?.activeQuery == nil || session?.isRunningQuery == true)
            Button("Stop") { session?.stop() }
                .keyboardShortcut(".")
                .disabled(!(session?.canStop ?? false))
            Divider()
            Button("Format") { session?.activeQuery?.format() }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(session?.activeQuery?.isBlank ?? true)
            if Intelligence.isAvailable {
                Divider()
                Button("Describe with Apple Intelligence…") { session?.activeQuery?.assistant.showRequest() }
                    .keyboardShortcut("d", modifiers: [.command, .option])
                    .disabled(session?.activeQuery == nil)
                Button("Explain Query") {
                    if let session, let query = session.activeQuery { session.explainQuery(query) }
                }
                .disabled(session?.activeQuery?.isBlank ?? true)
            }
        }
        CommandGroup(after: .textEditing) {
            Section {
                // On iPad, ⌘F is Find in the Edit menu; the grid answers it by filtering rows,
                // and text views by finding text.
                Button("Filter Rows…") { session?.focusFilter() }
                    #if os(macOS)
                .keyboardShortcut("f")
                    #endif
                    .disabled(session?.grid == nil)
                Button("Clear Filters") { session?.filterBar.clear() }
                    .disabled(session?.grid?.spec.filters.isEmpty ?? true)
            }
        }
    }
}
