import AppIntents
import CoreSpotlight
import Foundation

/// Shortcuts that need no setup. Shortcuts shows a tile for each value of a parameter in a
/// phrase, so only Ask About Database, Count Rows and Run Saved Query name one. The others
/// ask which database or table to use.
struct TabletShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskDatabaseIntent(),
            phrases: [
                "Ask \(.applicationName) about \(\.$database)",
                "Ask \(.applicationName) a question",
            ],
            shortTitle: "Ask About Database",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: CountRowsIntent(),
            phrases: [
                "Count rows in \(\.$table) with \(.applicationName)",
                "How many rows are in \(\.$table) in \(.applicationName)",
                "Count rows in a table with \(.applicationName)",
            ],
            shortTitle: "Count Rows",
            systemImageName: "number"
        )
        AppShortcut(
            intent: RunSavedQueryIntent(),
            phrases: [
                "Run \(\.$query) in \(.applicationName)",
                "Run a saved query in \(.applicationName)",
            ],
            shortTitle: "Run Saved Query",
            systemImageName: "play"
        )
        AppShortcut(
            intent: OpenTableIntent(),
            phrases: ["Show a table in \(.applicationName)"],
            shortTitle: "Show Table",
            systemImageName: "tablecells"
        )
        AppShortcut(
            intent: OpenDatabaseIntent(),
            phrases: ["Open a database in \(.applicationName)"],
            shortTitle: "Open Database",
            systemImageName: "cylinder.split.1x2"
        )
        AppShortcut(
            intent: ExportTableIntent(),
            phrases: ["Export a table from \(.applicationName)"],
            shortTitle: "Export Table",
            systemImageName: "square.and.arrow.up"
        )
    }
}

/// Tells the system about the databases in the ``DatabaseLibrary``.
nonisolated enum IntentDonations {
    /// Updates the names Siri listens for in App Shortcuts, and on the Mac, what Spotlight
    /// finds. Spotlight results open in Tablet, which only the Mac can do for a database that
    /// isn't open.
    static func libraryDidChange() {
        TabletShortcuts.updateAppShortcutParameters()
        #if os(macOS)
        let entries = DatabaseLibrary.shared.entries
        Task.detached(priority: .utility) {
            let index = CSSearchableIndex.default()
            do {
                try await index.deleteAppEntities(ofType: DatabaseEntity.self)
                try await index.deleteAppEntities(ofType: TableEntity.self)
                try await index.indexAppEntities(entries.map(DatabaseEntity.init))
                try await index.indexAppEntities(entries.flatMap { entry in entry.tables.map { TableEntity($0, in: entry) } })
            } catch {
                Telemetry.report("SPOTLIGHT_INDEX_FAILED", ["error": error.localizedDescription])
            }
        }
        #endif
    }
}
