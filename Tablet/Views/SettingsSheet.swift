#if !os(macOS)
import SwiftUI

/// Settings on iPhone, iPad and Apple Vision Pro, with what the Mac's About panel and Help menu
/// offer.
struct SettingsSheet: View {
    @AppStorage(GridAppearance.densityKey) private var density = GridDensity.regular
    @AppStorage(GridAppearance.alternatesRowsKey) private var alternatesRows = false
    @AppStorage(Preferences.showsPerformanceDetailsKey) private var showsPerformanceDetails = false
    @AppStorage(Preferences.refreshesOnChangeKey) private var refreshesOnChange = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Rows") {
                    Picker("Row Density", selection: $density) {
                        ForEach(GridDensity.allCases) { density in
                            Text(density.title).tag(density)
                        }
                    }
                    Toggle("Alternating Row Colors", isOn: $alternatesRows)
                }
                Section {
                    Toggle("Show Changes Other Apps Make", isOn: $refreshesOnChange)
                } footer: {
                    Text(
                        "When another app changes an open database, Tablet reloads the visible rows and keeps your place. Databases opened as snapshots, without their write-ahead log, don’t update."
                    )
                }
                FoldersSection()
                Section {
                    Toggle("Show Performance Details", isOn: $showsPerformanceDetails)
                } footer: {
                    Text("Shows page load times in the status bar and database open times in the inspector.")
                }
                UsageDataSection()
                Section("About") {
                    LabeledContent("Version", value: Self.version)
                    Link("Tablet Help", destination: ProjectLinks.help)
                    Link("Release Notes", destination: ProjectLinks.releases)
                    Link("Get Support", destination: ProjectLinks.support)
                    Link("Report an Issue", destination: ProjectLinks.newIssue)
                    Link("Privacy Policy", destination: ProjectLinks.privacyPolicy)
                    NavigationLink("Acknowledgements") { AcknowledgementsView().toolbarRole(.navigationStack) }
                }
            }
            .navigationTitle("Settings")
            .toolbarTitleDisplayMode(.inline)
            // Without these, each page takes on the document's bar: a leading title, and on the
            // first page a Back button beside Done.
            .toolbarRole(.navigationStack)
            .navigationBarBackButtonHidden()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

/// The folders Tablet may read, so databases in them open with their write-ahead log.
private struct FoldersSection: View {
    @State private var folders = FolderAccess.shared.folders

    var body: some View {
        if !folders.isEmpty {
            Section {
                ForEach(folders) { folder in
                    Label(folder.name, systemImage: "folder")
                }
                .onDelete { offsets in
                    for folder in offsets.map({ folders[$0] }) {
                        FolderAccess.shared.revoke(folder)
                    }
                    folders = FolderAccess.shared.folders
                }
            } header: {
                Text("Folder Access")
            } footer: {
                Text("Tablet reads the write-ahead log of databases in these folders. Swipe to remove a folder.")
            }
        }
    }
}

private struct AcknowledgementsView: View {
    var body: some View {
        List {
            Section {
                Text("Tablet is released under the MIT License.")
                Link("View the Source on GitHub", destination: ProjectLinks.repository)
            }
            ForEach(Acknowledgement.all, id: \.name) { acknowledgement in
                Section {
                    Text(acknowledgement.license)
                        .font(.footnote)
                        .textSelection(.enabled)
                } header: {
                    Link(acknowledgement.name, destination: acknowledgement.url)
                }
            }
        }
        .navigationTitle("Acknowledgements")
    }
}
#endif
