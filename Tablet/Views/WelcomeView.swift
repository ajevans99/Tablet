#if os(macOS)
import AppKit
import SwiftUI

/// Shows the welcome window when Tablet has nothing else to show.
///
/// `AppDelegate` shows it when Tablet launches without opening or restoring a document, in place
/// of the open panel AppKit would show, and when the Dock icon is clicked with no windows open.
/// Opening a window needs SwiftUI's `openWindow` action, which only views and commands get from
/// their environment; `TabletCommands` hands it over when the menu is built.
@MainActor enum WelcomeWindow {
    static let id = "welcome"

    private static var openWindow: OpenWindowAction?
    private static var showsWhenReady = false

    static func register(_ action: OpenWindowAction) {
        openWindow = action
        if showsWhenReady {
            showsWhenReady = false
            DispatchQueue.main.async { action(id: id) }
        }
    }

    static func show(_ tab: WelcomeTab? = nil) {
        guard !LaunchOptions.isQuiet else { return }
        if let tab { UserDefaults.standard.set(tab.rawValue, forKey: WelcomeTab.key) }
        if let openWindow {
            openWindow(id: id)
        } else {
            showsWhenReady = true
        }
    }
}

/// What the welcome window lists beside Open.
enum WelcomeTab: String {
    case recent
    case simulators

    static let key = "WelcomeTab"
}

/// Recent databases or those in the iOS Simulator, Open, and a place to drop files.
struct WelcomeView: View {
    @Environment(\.openDocument) private var openDocument
    @Environment(\.dismissWindow) private var dismissWindow
    @AppStorage(WelcomeTab.key) private var tab = WelcomeTab.recent
    @State private var recents: [URL] = []
    @State private var selection: URL?
    @State private var isDropTargeted = false
    /// Bumped to bounce Open's folder when files are dragged over the window.
    @State private var dropBounces = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            intro
                .frame(width: 300)
            Divider()
            VStack(spacing: 0) {
                Picker("Show", selection: $tab) {
                    Text("Recent").tag(WelcomeTab.recent)
                    Text("Simulators").tag(WelcomeTab.simulators)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 4)
                Group {
                    switch tab {
                    case .recent: recentList
                    case .simulators: SimulatorList(open: open)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: 380)
        }
        .frame(height: 420)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(.tint, lineWidth: 3)
                    .background(Color.accentColor.opacity(0.06), in: .rect(cornerRadius: 14))
                    .padding(6)
                    .allowsHitTesting(false)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 1.02)))
            }
        }
        .animation(.snappy(duration: 0.2), value: isDropTargeted)
        .onChange(of: isDropTargeted) { _, targeted in
            if targeted { dropBounces += 1 }
        }
        .symbolEffectsRemoved(reduceMotion)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            open(files)
            return !files.isEmpty
        } isTargeted: {
            isDropTargeted = $0
        }
        .onAppear {
            recents = NSDocumentController.shared.recentDocumentURLs
            TabOpener.shared.openDocument = openDocument
        }
    }

    private var intro: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 128, height: 128)
                .accessibilityHidden(true)
            Text("Tablet")
                .font(.largeTitle.weight(.semibold))
                .padding(.top, 8)
            Text(Self.version)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            Spacer(minLength: 20)
            Button {
                NSDocumentController.shared.openDocument(nil)
            } label: {
                Label("Open Database…", systemImage: "folder")
                    .symbolEffect(.bounce, value: dropBounces)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .padding(.horizontal, 40)
            Text("Or drag a SQLite file here.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 10)
            Button("Open Sample Database", action: openSample)
                .buttonStyle(.link)
                .font(.caption)
                .padding(.top, 6)
            Spacer(minLength: 24)
            Link("Tablet on GitHub", destination: ProjectLinks.repository)
                .font(.caption)
                .padding(.bottom, 16)
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder private var recentList: some View {
        if recents.isEmpty {
            ContentUnavailableView(
                "No Recent Databases", systemImage: "clock",
                description: Text("Databases you open appear here."))
        } else {
            List(selection: $selection) {
                Section("Recent") {
                    ForEach(recents, id: \.self) { url in
                        RecentRow(url: url)
                            .tag(url)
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
    }

    private func open(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task {
            for url in urls {
                do {
                    try await openDocument(at: url)
                } catch {
                    NSApp.presentError(error)
                    return
                }
            }
            dismissWindow(id: WelcomeWindow.id)
        }
    }

    private func openSample() {
        do {
            open([try SampleDatabase.make(in: .applicationSupportDirectory.appending(path: "Sample"))])
        } catch {
            NSApp.presentError(error)
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(short) (\(build))"
    }
}

private struct RecentRow: View {
    var url: URL

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "cylinder.split.1x2")
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(Self.folder(of: url))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .padding(.vertical, 3)
        .help(url.path(percentEncoded: false))
    }

    /// The folder holding `url`, with the home folder shown as `~`. In the sandbox,
    /// `NSHomeDirectory()` is the app's container, so the real home comes from the user database.
    private static func folder(of url: URL) -> String {
        let folder = url.deletingLastPathComponent().path(percentEncoded: false)
        guard let home, folder.hasPrefix(home) else { return folder }
        return "~" + folder.dropFirst(home.count)
    }

    private static let home: String? = {
        guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else { return nil }
        return String(cString: directory)
    }()
}
#endif
