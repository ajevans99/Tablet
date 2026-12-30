#if os(macOS)
import AppKit
import SQLiteCore
import SwiftUI

/// The databases of apps in the iOS Simulator, by device and app, for the welcome window.
struct SimulatorList: View {
    /// Opens databases, closing the welcome window.
    var open: ([URL]) -> Void
    private var access = SimulatorAccess.shared
    @State private var selection: URL?
    /// Apps whose list was opened or closed from how it started: open when it's short.
    @State private var toggled: Set<URL> = []

    init(open: @escaping ([URL]) -> Void) {
        self.open = open
    }

    var body: some View {
        VStack(spacing: 0) {
            switch access.state {
            case .needsAccess(let problem):
                accessPrompt(problem: problem)
            case .scanning:
                ProgressView("Looking for databases…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(let devices) where devices.isEmpty:
                ContentUnavailableView {
                    Label("No Databases", systemImage: "iphone")
                } description: {
                    Text("None of the apps you’ve run in Simulator has a SQLite database yet.")
                } actions: {
                    Button("Look Again") { access.refresh() }
                }
            case .loaded(let devices):
                list(devices)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn’t Read the Simulators", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { access.refresh() }
                }
            }
            if access.hasAccess {
                footer
            }
        }
        .task { access.refresh() }
    }

    private func accessPrompt(problem: String?) -> some View {
        ContentUnavailableView {
            Label("iOS Simulator Databases", systemImage: "iphone")
        } description: {
            Text(
                problem
                    ?? "Open databases from apps you run in iOS Simulator. Tablet needs one-time permission to read the simulator folder."
            )
        } actions: {
            Button("Choose Simulator Folder…") { access.chooseFolder() }
        }
    }

    private func list(_ devices: [SimulatorDevice]) -> some View {
        List(selection: $selection) {
            ForEach(devices) { device in
                Section {
                    ForEach(device.containers) { container in
                        DisclosureGroup(isExpanded: isExpanded(container)) {
                            ForEach(container.databases) { database in
                                SimulatorDatabaseRow(database: database)
                                    .tag(database.url)
                            }
                        } label: {
                            ContainerLabel(container: container)
                        }
                    }
                } header: {
                    DeviceHeader(device: device)
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: URL.self) { urls in
            Button("Open") { open(Array(urls)) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
        } primaryAction: { urls in
            open(Array(urls))
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                access.refresh()
            } label: {
                Label("Look Again", systemImage: "arrow.clockwise")
            }
            .help("Look for databases again")
            Spacer()
            Menu {
                Button("Choose Another Folder…") { access.chooseFolder() }
                Button("Remove Folder Access") { access.forget() }
            } label: {
                Label("Simulator Folder", systemImage: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Simulator folder")
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func isExpanded(_ container: SimulatorContainer) -> Binding<Bool> {
        let startsOpen = container.databases.count <= 4
        return Binding {
            startsOpen != toggled.contains(container.url)
        } set: { isOpen in
            if isOpen == startsOpen { toggled.remove(container.url) } else { toggled.insert(container.url) }
        }
    }
}

private struct DeviceHeader: View {
    var device: SimulatorDevice

    var body: some View {
        HStack(spacing: 6) {
            Text(device.name)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(device.runtime)
                .foregroundStyle(.tertiary)
            if device.isBooted {
                Circle()
                    .fill(.green)
                    .frame(width: 6, height: 6)
                    .help("Running")
                    .accessibilityLabel("Running")
            }
        }
    }
}

private struct ContainerLabel: View {
    var container: SimulatorContainer

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: container.kind == .app ? "app" : "app.connected.to.app.below.fill")
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Text(container.databases.count, format: .number)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .accessibilityLabel(
                    container.databases.count == 1 ? String(localized: "1 database") : String(localized: "\(container.databases.count) databases"))
        }
        .help(container.identifier)
    }

    private var title: String {
        switch container.kind {
        case .app: container.appName ?? container.identifier
        case .appGroup: container.appName.map { "\($0) App Group" } ?? container.identifier
        }
    }
}

private struct SimulatorDatabaseRow: View {
    var database: SimulatorDatabase

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "cylinder.split.1x2")
                .foregroundStyle(.tint)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(database.url.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .padding(.vertical, 1)
        .help(database.path)
    }

    /// The folder in the container, its size and when it last changed.
    private var details: String {
        var parts: [String] = []
        let folder = (database.path as NSString).deletingLastPathComponent
        if !folder.isEmpty { parts.append(folder) }
        parts.append(database.size.formatted(.byteCount(style: .file)))
        if let modified = database.modified {
            parts.append(modified.formatted(.relative(presentation: .named)))
        }
        return parts.joined(separator: " · ")
    }
}
#endif
