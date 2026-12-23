#if os(macOS)
import AppKit
import Observation
import SQLiteCore

/// Tablet's access to the iOS Simulator's folder, which the sandbox allows only once the user
/// picks it, and the databases found there.
///
/// The folder the user picks is kept as a security-scoped bookmark and accessed from launch until
/// quit, before windows are restored, so simulator databases in Open Recent and restored windows
/// open as well as ones picked from the list.
@MainActor @Observable final class SimulatorAccess {
    static let shared = SimulatorAccess()

    enum State: Equatable {
        /// The user hasn't picked the folder, or Tablet can no longer read it.
        case needsAccess(problem: String?)
        case scanning
        case loaded([SimulatorDevice])
        case failed(String)
    }

    static let bookmarkKey = "SimulatorFolderBookmark"

    private(set) var state = State.needsAccess(problem: nil)
    /// The folder the user picked, while Tablet is accessing it.
    @ObservationIgnored private var folder: URL?
    /// Whether `folder`'s security scope was entered, and so must be left.
    @ObservationIgnored private var isAccessingScope = false
    @ObservationIgnored private var scan: Task<Void, Never>?

    var hasAccess: Bool { folder != nil }

    private init() {}

    /// Starts accessing the folder the user picked before, if any. Called at launch.
    func resume() {
        guard folder == nil, let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &isStale)
        else {
            state = .needsAccess(problem: "Tablet can no longer find the simulator folder. Choose it again.")
            return
        }
        // Outside the sandbox there's no scope to enter, and the folder is readable anyway.
        let isAccessingScope = url.startAccessingSecurityScopedResource()
        guard isAccessingScope || FileManager.default.isReadableFile(atPath: url.path(percentEncoded: false)) else {
            state = .needsAccess(problem: "Tablet can no longer read the simulator folder. Choose it again.")
            return
        }
        folder = url
        self.isAccessingScope = isAccessingScope
        if isStale, let fresh = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess]) {
            UserDefaults.standard.set(fresh, forKey: Self.bookmarkKey)
        }
    }

    /// Looks for databases again, if Tablet can read the folder.
    func refresh() {
        resume()
        guard let folder else {
            // Whatever went wrong, the way forward is choosing the folder.
            if case .needsAccess = state {} else { state = .needsAccess(problem: nil) }
            return
        }
        guard let devices = SimulatorDatabases.devicesFolder(in: folder) else {
            state = .needsAccess(problem: "“\(folder.lastPathComponent)” no longer contains any simulators. Choose the Devices folder again.")
            return
        }
        scan?.cancel()
        if case .loaded = state {} else { state = .scanning }
        scan = Task {
            do {
                let found = try await Self.scan(devices)
                guard !Task.isCancelled else { return }
                state = .loaded(found)
            } catch is CancellationError {
            } catch {
                // A scan cut short by `forget()` fails to read the folder; that's not news.
                guard !Task.isCancelled else { return }
                state = .failed(error.localizedDescription)
            }
        }
    }

    /// Reads the folder off the main thread; a newer scan cancels it.
    @concurrent private static func scan(_ devices: URL) async throws -> [SimulatorDevice] {
        try SimulatorDatabases.scan(devices)
    }

    /// Asks the user for the simulator folder, opening the panel where it usually is.
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.message = "Choose the Devices folder so Tablet can find app databases in iOS Simulator. Tablet only reads from this folder."
        panel.prompt = "Allow Access"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = SimulatorDatabases.defaultDevicesFolder()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        adopt(url)
    }

    /// Remembers `url`, a folder the user chose, as the simulator folder and looks in it.
    func adopt(_ url: URL) {
        guard SimulatorDatabases.devicesFolder(in: url) != nil else {
            let alert = NSAlert()
            alert.messageText = "No Simulators in “\(url.lastPathComponent)”"
            alert.informativeText = "Choose the Devices folder in ~/Library/Developer/CoreSimulator, where Xcode keeps the simulators."
            alert.runModal()
            return
        }
        guard let bookmark = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess]) else {
            state = .needsAccess(problem: "Tablet couldn’t save access to “\(url.lastPathComponent)”. Choose it again.")
            return
        }
        stopAccessing()
        UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey)
        state = .scanning
        refresh()
    }

    /// Stops reading the folder and forgets it.
    func forget() {
        scan?.cancel()
        stopAccessing()
        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
        state = .needsAccess(problem: nil)
    }

    private func stopAccessing() {
        if isAccessingScope { folder?.stopAccessingSecurityScopedResource() }
        folder = nil
        isAccessingScope = false
    }
}
#endif
