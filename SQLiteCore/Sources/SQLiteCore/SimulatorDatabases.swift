import Foundation

/// A simulated device in Xcode's simulator folder, with the databases its apps keep.
public struct SimulatorDevice: Sendable, Hashable, Identifiable {
    /// The device's UDID, its folder's name.
    public var id: String
    public var name: String
    /// `iOS 27.3`, from the device's runtime.
    public var runtime: String
    public var isBooted: Bool
    public var lastUsed: Date?
    /// Apps and app groups with at least one database, by name.
    public var containers: [SimulatorContainer]
}

/// An app's data container, or an app group's shared container, on a simulated device.
public struct SimulatorContainer: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        case app
        case appGroup
    }

    public var url: URL
    public var kind: Kind
    /// The app's bundle identifier, or the group's identifier.
    public var identifier: String
    /// The app's display name. An app group gets the name of the installed app its identifier
    /// names, when there is one: `group.com.example.notes` belongs to `com.example.notes`, or
    /// failing that to `com.example.notes.dev`.
    public var appName: String?
    public var databases: [SimulatorDatabase]
    public var id: URL { url }
}

/// A SQLite file in a simulator container.
public struct SimulatorDatabase: Sendable, Hashable, Identifiable {
    public var url: URL
    /// Its path in the container, such as `Library/Application Support/default.store`.
    public var path: String
    public var size: Int64
    public var modified: Date?
    public var id: URL { url }
}

/// Finds the SQLite databases of apps installed on the simulators in Xcode's
/// `~/Library/Developer/CoreSimulator/Devices` folder.
///
/// Only apps the user installed are searched (those under `Containers/Bundle/Application`), plus
/// app groups that aren't Apple's. Files are recognized by SQLite's header, not by name, so
/// `default.store` and `Cache.db` are found as readily as `app.sqlite`. Foundation's and
/// WebKit's own databases (URL caches, HTTP storage) are left out.
public enum SimulatorDatabases {
    /// How far below a container to look, and how many files to look at in each.
    public struct Limits: Sendable {
        public var depth = 12
        public var files = 20_000

        public init(depth: Int = 12, files: Int = 20_000) {
            self.depth = depth
            self.files = files
        }
    }

    /// `~/Library/Developer/CoreSimulator/Devices` in the real home folder, not the sandbox
    /// container's.
    public static func defaultDevicesFolder() -> URL? {
        guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else { return nil }
        return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
            .appending(path: "Library/Developer/CoreSimulator/Devices", directoryHint: .isDirectory)
    }

    /// The devices folder in or at `folder`: the folder itself, or its `Devices` or
    /// `CoreSimulator/Devices` subfolder. `nil` when none of them holds simulated devices.
    public static func devicesFolder(in folder: URL) -> URL? {
        let candidates = [folder, folder.appending(path: "Devices"), folder.appending(path: "CoreSimulator/Devices")]
        return candidates.first { candidate in
            let fm = FileManager.default
            if fm.fileExists(atPath: candidate.appending(path: "device_set.plist").path(percentEncoded: false)) { return true }
            let children = (try? fm.contentsOfDirectory(at: candidate, includingPropertiesForKeys: nil)) ?? []
            return children.contains { fm.fileExists(atPath: $0.appending(path: "device.plist").path(percentEncoded: false)) }
        }
    }

    /// The devices in `devicesFolder` that have apps with databases: the booted ones first, then
    /// the most recently used. Checks for cancellation between containers.
    public static func scan(_ devicesFolder: URL, limits: Limits = Limits()) throws -> [SimulatorDevice] {
        let fm = FileManager.default
        let folders = try fm.contentsOfDirectory(at: devicesFolder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        var devices: [SimulatorDevice] = []
        for folder in folders {
            try Task.checkCancellation()
            guard let plist = propertyList(at: folder.appending(path: "device.plist")),
                plist["isDeleted"] as? Bool != true
            else { continue }
            let containers = try scanContainers(of: folder.appending(path: "data/Containers"), limits: limits)
            guard !containers.isEmpty else { continue }
            devices.append(
                SimulatorDevice(
                    id: plist["UDID"] as? String ?? folder.lastPathComponent,
                    name: plist["name"] as? String ?? folder.lastPathComponent,
                    runtime: runtimeName(plist["runtime"] as? String ?? ""),
                    isBooted: plist["state"] as? Int == 3,
                    lastUsed: plist["lastUsedAt"] as? Date,
                    containers: containers))
        }
        return devices.sorted {
            if $0.isBooted != $1.isBooted { return $0.isBooted }
            if $0.lastUsed != $1.lastUsed { return ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// `com.apple.CoreSimulator.SimRuntime.iOS-27-3` as `iOS 27.3`.
    static func runtimeName(_ identifier: String) -> String {
        let last = identifier.split(separator: ".").last.map(String.init) ?? identifier
        let parts = last.split(separator: "-")
        guard let platform = parts.first, parts.count > 1 else { return last }
        let name = platform == "xrOS" ? "visionOS" : String(platform)
        return name + " " + parts.dropFirst().joined(separator: ".")
    }

    private static let metadataFile = ".com.apple.mobile_container_manager.metadata.plist"

    private static func scanContainers(of containers: URL, limits: Limits) throws -> [SimulatorContainer] {
        // Apps the user installed, by bundle identifier, with their names.
        var apps: [String: String] = [:]
        for bundle in children(of: containers.appending(path: "Bundle/Application")) {
            guard let identifier = identifier(of: bundle) else { continue }
            let app = children(of: bundle).first { $0.pathExtension == "app" }
            let info = app.flatMap { propertyList(at: $0.appending(path: "Info.plist")) }
            apps[identifier] = (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String) ?? identifier
        }

        var result: [SimulatorContainer] = []
        for folder in children(of: containers.appending(path: "Data/Application")) {
            try Task.checkCancellation()
            guard let identifier = identifier(of: folder), let name = apps[identifier] else { continue }
            let databases = try findDatabases(in: folder, limits: limits)
            guard !databases.isEmpty else { continue }
            result.append(SimulatorContainer(url: folder, kind: .app, identifier: identifier, appName: name, databases: databases))
        }
        for folder in children(of: containers.appending(path: "Shared/AppGroup")) {
            try Task.checkCancellation()
            guard let identifier = identifier(of: folder), !isApples(identifier) else { continue }
            let databases = try findDatabases(in: folder, limits: limits)
            guard !databases.isEmpty else { continue }
            result.append(
                SimulatorContainer(url: folder, kind: .appGroup, identifier: identifier, appName: owner(of: identifier, in: apps), databases: databases))
        }
        return result.sorted {
            let names = ($0.appName ?? $0.identifier, $1.appName ?? $1.identifier)
            if names.0 != names.1 { return names.0.localizedStandardCompare(names.1) == .orderedAscending }
            return $0.kind == .app && $1.kind == .appGroup
        }
    }

    /// The name of the app an app group belongs to: the app with the group's identifier, or the
    /// one with the shortest identifier inside it or containing it (an app rather than its
    /// extensions or variants).
    static func owner(of group: String, in apps: [String: String]) -> String? {
        guard group.hasPrefix("group.") else { return nil }
        let name = String(group.dropFirst("group.".count))
        if let app = apps[name] { return app }
        return apps.filter { $0.key.hasPrefix(name + ".") || name.hasPrefix($0.key + ".") }
            .min { ($0.key.count, $0.key) < ($1.key.count, $1.key) }?.value
    }

    private static func isApples(_ identifier: String) -> Bool {
        identifier.hasPrefix("com.apple.") || identifier.hasPrefix("group.com.apple.")
    }

    /// Paths in a container whose databases belong to the system, not the app.
    static func isSystemDatabase(_ path: String) -> Bool {
        if path.hasPrefix("Library/HTTPStorages/") || path.hasPrefix("Library/WebKit/") || path.hasPrefix("SystemData/") {
            return true
        }
        // URLCache keeps its index in Library/Caches/<bundle identifier>/Cache.db.
        return path.hasPrefix("Library/Caches/") && (path as NSString).lastPathComponent == "Cache.db"
    }

    /// The SQLite files in `folder`, by path.
    static func findDatabases(in folder: URL, limits: Limits) throws -> [SimulatorDatabase] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard
            let enumerator = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants])
        else { return [] }
        let base = folder.standardizedFileURL.path(percentEncoded: false)
        let prefix = base.hasSuffix("/") ? base : base + "/"
        var databases: [SimulatorDatabase] = []
        var seen = 0
        while let url = enumerator.nextObject() as? URL {
            if enumerator.level > limits.depth {
                enumerator.skipDescendants()
                continue
            }
            seen += 1
            if seen > limits.files { break }
            if seen % 500 == 0 { try Task.checkCancellation() }
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                let size = values.fileSize, size >= DatabaseFileHeader.size
            else { continue }
            let full = url.standardizedFileURL.path(percentEncoded: false)
            let path = full.hasPrefix(prefix) ? String(full.dropFirst(prefix.count)) : url.lastPathComponent
            guard !isSystemDatabase(path), hasSQLiteHeader(url) else { continue }
            databases.append(SimulatorDatabase(url: url, path: path, size: Int64(size), modified: values.contentModificationDate))
        }
        return databases.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private static func hasSQLiteHeader(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: DatabaseFileHeader.magic.count) else { return false }
        return Array(bytes) == DatabaseFileHeader.magic
    }

    private static func children(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
    }

    private static func identifier(of container: URL) -> String? {
        propertyList(at: container.appending(path: metadataFile))?["MCMMetadataIdentifier"] as? String
    }

    private static func propertyList(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }
}
