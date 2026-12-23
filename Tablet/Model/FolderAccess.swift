#if !os(macOS)
import Foundation
import Synchronization

/// Folders someone let Tablet read, so databases opened from them can use their write-ahead log.
///
/// Opening a document from Files grants access to that one file. A database in WAL mode also
/// needs the `-wal` and `-shm` files beside it, so without the folder Tablet can only show an
/// immutable snapshot. Granted folders are remembered as bookmarks and stay accessible while
/// Tablet runs.
nonisolated final class FolderAccess: Sendable {
    static let shared = FolderAccess()

    struct Folder: Identifiable, Hashable, Sendable {
        var url: URL
        var bookmark: Data
        var id: Data { bookmark }
        var name: String { FileManager.default.displayName(atPath: url.path(percentEncoded: false)) }
    }

    private static let key = "GrantedFolders"
    private let state = Mutex<[Folder]?>(nil)

    /// The granted folders, resolved and in use.
    var folders: [Folder] {
        state.withLock { state in
            if state == nil { state = Self.resolveSaved() }
            return state ?? []
        }
    }

    /// Whether a granted folder contains `file`, which also starts using that folder.
    func covers(_ file: URL) -> Bool {
        folders.contains { Self.folder($0.url, contains: file) }
    }

    static func folder(_ folder: URL, contains file: URL) -> Bool {
        path(of: file).hasPrefix(path(of: folder) + "/")
    }

    /// Remembers a folder from the folder picker. Throws if its bookmark can't be made.
    func grant(_ folder: URL) throws {
        let didStart = folder.startAccessingSecurityScopedResource()
        do {
            let bookmark = try folder.bookmarkData()
            let path = Self.path(of: folder)
            state.withLock { state in
                var folders = state ?? Self.resolveSaved()
                folders.removeAll { Self.path(of: $0.url) == path }
                folders.append(Folder(url: folder, bookmark: bookmark))
                state = folders
                Self.save(folders)
            }
        } catch {
            if didStart { folder.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    func revoke(_ folder: Folder) {
        state.withLock { state in
            var folders = state ?? Self.resolveSaved()
            folders.removeAll { $0.bookmark == folder.bookmark }
            state = folders
            Self.save(folders)
        }
        folder.url.stopAccessingSecurityScopedResource()
    }

    private static func resolveSaved() -> [Folder] {
        let saved = UserDefaults.standard.array(forKey: key) as? [Data] ?? []
        var folders: [Folder] = []
        for data in saved {
            var isStale = false
            guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &isStale),
                url.startAccessingSecurityScopedResource()
            else { continue }
            let bookmark = isStale ? (try? url.bookmarkData()) ?? data : data
            folders.append(Folder(url: url, bookmark: bookmark))
        }
        if folders.map(\.bookmark) != saved { save(folders) }
        return folders
    }

    private static func save(_ folders: [Folder]) {
        UserDefaults.standard.set(folders.map(\.bookmark), forKey: key)
    }

    /// Files may report the same place as `/private/var/…` or `/var/…`, and a folder's path
    /// may end in a slash.
    private static func path(of url: URL) -> String {
        var path = url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
#endif
