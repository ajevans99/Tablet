import Foundation
import SQLiteCore
import Synchronization

/// The databases opened in Tablet, which Shortcuts, Siri and Spotlight can use.
///
/// Each entry keeps a bookmark to the file, so actions can read it later without a window, and
/// the names of its tables and views as of the last open. Entries live in a JSON file in the
/// app's container, newest first, and the oldest are dropped past ``limit``.
nonisolated final class DatabaseLibrary: Sendable {
    static let shared = DatabaseLibrary()
    static let limit = 50

    struct Entry: Codable, Hashable, Sendable, Identifiable {
        struct Table: Codable, Hashable, Sendable {
            var name: String
            /// The Core Data entity the table holds, if it's one.
            var title: String?
            var isView: Bool
        }

        var id: UUID
        var name: String
        /// The file's ``Foundation/URL/stableFilePath``, which also finds its saved queries.
        var path: String
        var bookmark: Data
        var lastOpened: Date
        var tables: [Table]

        var url: URL {
            if path.hasPrefix("~/") {
                return URL(filePath: NSHomeDirectory()).appending(path: String(path.dropFirst(2)), directoryHint: .notDirectory)
            }
            return URL(filePath: path)
        }
        /// The folder the file is in, for telling apart databases with the same name.
        var folderName: String {
            FileManager.default.displayName(atPath: url.deletingLastPathComponent().path(percentEncoded: false))
        }
    }

    private let fileURL: URL
    private let state = Mutex<[Entry]?>(nil)
    /// Called after the entries change, outside the lock.
    private let onChange: @Sendable () -> Void

    init(directory: URL? = nil, onChange: @escaping @Sendable () -> Void = { IntentDonations.libraryDidChange() }) {
        let directory = directory ?? URL.applicationSupportDirectory.appending(path: "Tablet", directoryHint: .isDirectory)
        fileURL = directory.appending(path: "Library.json")
        self.onChange = onChange
    }

    var entries: [Entry] {
        state.withLock { state in
            if state == nil { state = load() }
            return state ?? []
        }
    }

    func entry(id: UUID) -> Entry? {
        entries.first { $0.id == id }
    }

    /// Remembers a database that was just opened, with its tables, and returns its entry's
    /// identifier. A file opened before keeps its identifier, so shortcuts that use it keep
    /// working.
    @discardableResult
    func record(_ url: URL, schema: DatabaseSchema, coreData: CoreDataStore?) -> UUID? {
        guard let bookmark = try? Self.bookmark(for: url) else {
            Telemetry.report("LIBRARY_BOOKMARK_FAILED", ["file": url.lastPathComponent])
            return nil
        }
        let tables = (schema.tables + schema.views).filter { summary in
            !summary.isSystem && coreData?.table(for: summary)?.kind != .system
        }.map { summary in
            Entry.Table(name: summary.name, title: coreData?.title(of: summary), isView: summary.kind == .view)
        }
        let path = url.stableFilePath
        let key = Self.key(for: url)
        var id = UUID()
        update { entries in
            if let existing = entries.first(where: { Self.key(for: $0.url) == key }) { id = existing.id }
            entries.removeAll { Self.key(for: $0.url) == key }
            entries.insert(
                Entry(id: id, name: url.lastPathComponent, path: path, bookmark: bookmark, lastOpened: .now, tables: tables),
                at: 0)
            if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        }
        return id
    }

    func remove(id: UUID) {
        update { $0.removeAll { $0.id == id } }
    }

    func removeAll() {
        update { $0.removeAll() }
    }

    /// Replaces a bookmark the system reported as stale.
    func refresh(_ entry: Entry, bookmark: Data) {
        update { entries in
            guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
            entries[index].bookmark = bookmark
        }
    }

    private func update(_ body: (inout [Entry]) -> Void) {
        let changed = state.withLock { state -> Bool in
            var entries = state ?? load()
            let before = entries
            body(&entries)
            state = entries
            guard entries != before else { return false }
            save(entries)
            return true
        }
        if changed { onChange() }
    }

    private func load() -> [Entry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([Entry].self, from: data)) ?? []
    }

    private func save(_ entries: [Entry]) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(entries).write(to: fileURL, options: .atomic)
        } catch {
            Telemetry.report("LIBRARY_SAVE_FAILED", ["error": error.localizedDescription])
        }
    }

    static func bookmark(for url: URL) throws -> Data {
        #if os(macOS)
        try url.bookmarkData(options: .withSecurityScope)
        #else
        try url.bookmarkData()
        #endif
    }

    static func resolve(_ bookmark: Data) throws -> (url: URL, isStale: Bool) {
        var isStale = false
        #if os(macOS)
        let url = try URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &isStale)
        #else
        let url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale)
        #endif
        return (url, isStale)
    }

    /// Identifies a file across launches. Files may report the same place as `/private/var/…`
    /// or `/var/…`, and on iPhone, iPad and Apple Vision Pro, the app's container can move.
    static func key(for url: URL) -> String {
        #if os(macOS)
        url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        #else
        url.stableFilePath
        #endif
    }
}
