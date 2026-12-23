import Foundation
import GRDB
import Testing

@testable import SQLiteCore

/// A simulator folder laid out as CoreSimulator lays it out, with apps the user installed,
/// Apple's apps, app groups and the system's own databases.
struct SimulatorDatabasesTests {
    let root: URL
    let devices: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "SimulatorDatabasesTests-\(UUID().uuidString)")
        devices = root.appending(path: "CoreSimulator/Devices")
        try write(["DefaultDevices": [:]], to: devices.appending(path: "device_set.plist"))
    }

    private func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ plist: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: url)
    }

    private func database(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let queue = try DatabaseQueue(path: url.path)
        try queue.write { try $0.execute(sql: "CREATE TABLE t(x); INSERT INTO t VALUES (1)") }
        try queue.close()
    }

    private func device(_ udid: String, name: String, state: Int, lastUsed: Date, deleted: Bool = false) throws -> URL {
        let folder = devices.appending(path: udid)
        try write(
            [
                "UDID": udid, "name": name, "runtime": "com.apple.CoreSimulator.SimRuntime.iOS-27-3", "state": state,
                "lastUsedAt": lastUsed, "isDeleted": deleted,
            ], to: folder.appending(path: "device.plist"))
        return folder.appending(path: "data/Containers")
    }

    private func container(_ folder: URL, identifier: String) throws -> URL {
        try write(["MCMMetadataIdentifier": identifier], to: folder.appending(path: ".com.apple.mobile_container_manager.metadata.plist"))
        return folder
    }

    private func installApp(_ containers: URL, identifier: String, name: String) throws -> URL {
        let bundle = try container(containers.appending(path: "Bundle/Application/\(UUID().uuidString)"), identifier: identifier)
        try write(["CFBundleDisplayName": name, "CFBundleName": "Product"], to: bundle.appending(path: "\(name).app/Info.plist"))
        return try container(containers.appending(path: "Data/Application/\(UUID().uuidString)"), identifier: identifier)
    }

    @Test func findsDatabasesOfInstalledAppsAndTheirGroups() throws {
        defer { remove() }
        let phone = try device("PHONE", name: "iPhone 17", state: 3, lastUsed: Date(timeIntervalSince1970: 1_000))
        let notes = try installApp(phone, identifier: "com.example.notes", name: "Notes Plus")
        try database(at: notes.appending(path: "Library/Application Support/default.store"))
        try database(at: notes.appending(path: "Documents/Archive/old.db"))
        try "not a database".write(to: notes.appending(path: "Documents/readme.sqlite"), atomically: true, encoding: .utf8)
        try database(at: notes.appending(path: "Library/Caches/com.example.notes/Cache.db"))
        try database(at: notes.appending(path: "Library/HTTPStorages/com.example.notes/httpstorages.sqlite"))
        // Installed with nothing to show.
        _ = try installApp(phone, identifier: "com.example.empty", name: "Empty")
        // Apple's app: its data container has no installed bundle.
        let safari = try container(phone.appending(path: "Data/Application/\(UUID().uuidString)"), identifier: "com.apple.mobilesafari")
        try database(at: safari.appending(path: "Library/Safari/History.db"))
        let group = try container(phone.appending(path: "Shared/AppGroup/\(UUID().uuidString)"), identifier: "group.com.example.notes")
        try database(at: group.appending(path: "Shared.sqlite"))
        let appleGroup = try container(phone.appending(path: "Shared/AppGroup/\(UUID().uuidString)"), identifier: "group.com.apple.notes")
        try database(at: appleGroup.appending(path: "NoteStore.sqlite"))

        let found = try SimulatorDatabases.scan(devices)
        let device = try #require(found.first)
        #expect(found.count == 1)
        #expect(device.id == "PHONE")
        #expect(device.name == "iPhone 17")
        #expect(device.runtime == "iOS 27.3")
        #expect(device.isBooted)
        #expect(device.containers.map(\.identifier) == ["com.example.notes", "group.com.example.notes"])
        #expect(device.containers.map(\.kind) == [.app, .appGroup])
        #expect(device.containers.map(\.appName) == ["Notes Plus", "Notes Plus"])
        #expect(device.containers[0].databases.map(\.path) == ["Documents/Archive/old.db", "Library/Application Support/default.store"])
        #expect(device.containers[1].databases.map(\.path) == ["Shared.sqlite"])
        #expect(device.containers[0].databases.allSatisfy { $0.size >= 512 })
    }

    @Test func listsBootedDevicesFirstThenRecentlyUsed() throws {
        defer { remove() }
        for (udid, state, used) in [("OLD", 1, 100.0), ("BOOTED", 3, 50.0), ("RECENT", 1, 200.0)] {
            let containers = try device(udid, name: udid, state: state, lastUsed: Date(timeIntervalSince1970: used))
            let app = try installApp(containers, identifier: "com.example.\(udid.lowercased())", name: udid)
            try database(at: app.appending(path: "data.sqlite"))
        }
        let gone = try device("GONE", name: "Gone", state: 1, lastUsed: .now, deleted: true)
        try database(at: try installApp(gone, identifier: "com.example.gone", name: "Gone").appending(path: "data.sqlite"))

        #expect(try SimulatorDatabases.scan(devices).map(\.id) == ["BOOTED", "RECENT", "OLD"])
    }

    @Test func findsTheDevicesFolderFromItsParents() throws {
        defer { remove() }
        let containers = try device("PHONE", name: "iPhone", state: 1, lastUsed: .now)
        _ = containers
        #expect(SimulatorDatabases.devicesFolder(in: devices)?.standardizedFileURL == devices.standardizedFileURL)
        #expect(SimulatorDatabases.devicesFolder(in: devices.deletingLastPathComponent())?.standardizedFileURL == devices.standardizedFileURL)
        #expect(SimulatorDatabases.devicesFolder(in: root)?.standardizedFileURL == devices.standardizedFileURL)
        #expect(SimulatorDatabases.devicesFolder(in: devices.appending(path: "PHONE")) == nil)
    }

    @Test func groupsBelongToTheAppTheyName() {
        let apps = ["com.example.notes": "Notes", "com.example.notes.dev": "Notes Dev", "com.example.notes.widget": "Widget"]
        #expect(SimulatorDatabases.owner(of: "group.com.example.notes", in: apps) == "Notes")
        #expect(SimulatorDatabases.owner(of: "group.com.example.notes", in: ["com.example.notes.dev": "Notes Dev"]) == "Notes Dev")
        #expect(SimulatorDatabases.owner(of: "group.com.example.notes.shared", in: apps) == "Notes")
        #expect(SimulatorDatabases.owner(of: "group.com.example.notesy", in: apps) == nil)
        #expect(SimulatorDatabases.owner(of: "com.example.notes", in: apps) == nil)
    }

    @Test func namesRuntimes() {
        #expect(SimulatorDatabases.runtimeName("com.apple.CoreSimulator.SimRuntime.iOS-27-3") == "iOS 27.3")
        #expect(SimulatorDatabases.runtimeName("com.apple.CoreSimulator.SimRuntime.watchOS-27-0") == "watchOS 27.0")
        #expect(SimulatorDatabases.runtimeName("com.apple.CoreSimulator.SimRuntime.xrOS-27-0") == "visionOS 27.0")
    }
}
