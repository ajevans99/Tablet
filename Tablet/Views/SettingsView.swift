import SwiftUI

/// Keys for preferences other than the grid's appearance, which `GridAppearance` names.
enum Preferences {
    /// Page timings in the status bar and open timings in the inspector, for diagnosing speed.
    static let showsPerformanceDetailsKey = "ShowsPerformanceDetails"
    /// Whether open databases are checked for changes other apps make; on unless turned off.
    static let refreshesOnChangeKey = "RefreshesOnChange"

    /// Read with `bool(forKey:)`, which also understands a launch argument's "NO".
    static var refreshesOnChange: Bool {
        UserDefaults.standard.object(forKey: refreshesOnChangeKey) == nil || UserDefaults.standard.bool(forKey: refreshesOnChangeKey)
    }
}

/// Tablet ▸ Settings (⌘,). Row density and alternating rows are also in the View menu.
struct SettingsView: View {
    @AppStorage(GridAppearance.densityKey) private var density = GridDensity.regular
    @AppStorage(GridAppearance.alternatesRowsKey) private var alternatesRows = false
    @AppStorage(Preferences.showsPerformanceDetailsKey) private var showsPerformanceDetails = false
    @AppStorage(Preferences.refreshesOnChangeKey) private var refreshesOnChange = true

    var body: some View {
        Form {
            Section("Rows") {
                Picker("Row density", selection: $density) {
                    ForEach(GridDensity.allCases) { density in
                        Text(density.title).tag(density)
                    }
                }
                Toggle("Alternating row colors", isOn: $alternatesRows)
            }
            Section {
                Toggle("Show changes other apps make", isOn: $refreshesOnChange)
            } footer: {
                Text(
                    "Checks open databases every second and reads the rows on screen again when another app has changed them, keeping your place. A database opened as a snapshot, without its write-ahead log, can’t show changes."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle("Show performance details", isOn: $showsPerformanceDetails)
            } footer: {
                Text("Adds how long each page of rows took to load to the status bar, and how long opening took to the inspector’s Database pane.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}
