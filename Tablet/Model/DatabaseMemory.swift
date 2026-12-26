import CryptoKit
import Foundation
import SQLiteCore

/// Remembers each database's queries and what its window showed, so it opens the way it was left,
/// even after it's renamed or moved.
///
/// Each database has a record in one file. Its queries are in a file of their own, named by the
/// record's identifier. All of it is in the app's container and never in the database.
enum DatabaseMemory {
    private static let folder = URL.applicationSupportDirectory.appending(path: "Tablet", directoryHint: .isDirectory)
    private static let file = folder.appending(path: "Databases.plist")
    private static let queries = folder.appending(path: "Queries", directoryHint: .isDirectory)

    private static var records: DatabaseRecords = load()

    private static func load() -> DatabaseRecords {
        if let data = try? Data(contentsOf: file), let records = try? PropertyListDecoder().decode(DatabaseRecords.self, from: data) {
            return records
        }
        // Before there were records, databases were in the library that Shortcuts uses, and it has
        // bookmarks. They find the queries of one that was renamed since.
        var records = DatabaseRecords()
        for entry in DatabaseLibrary.shared.entries {
            let holdsWork = FileManager.default.fileExists(atPath: earlierQueries(at: entry.path).path(percentEncoded: false))
            records.save(DatabaseRecord(id: entry.id, path: entry.path, bookmark: entry.bookmark, used: entry.lastOpened, holdsWork: holdsWork))
        }
        return records
    }

    private static func save() {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try encoder.encode(records).write(to: file, options: .atomic)
        } catch {
            Telemetry.report("MEMORY_SAVE_FAILED", ["error": error.localizedDescription])
        }
    }

    private static func store(_ record: DatabaseRecord) {
        for removed in records.save(record) { try? FileManager.default.removeItem(at: queryStore(for: removed.id).url) }
        save()
    }

    // MARK: Records

    /// The record of a database that's opening, made if there isn't one, and where the database
    /// was before if it has moved.
    static func open(_ database: URL) -> (record: DatabaseRecord, movedFrom: String?) {
        let path = database.stableFilePath
        let known = records.record(at: path) {
            URL(stableFilePath: $0).exists
        } resolve: {
            resolve($0, forAccess: false)?.stableFilePath
        }
        var record = known ?? DatabaseRecord(path: path)
        adoptQueries(of: record)
        record.path = path
        record.used = .now
        store(record)
        renew(record.id, at: database)
        return (record, known.flatMap { $0.path == path ? nil : $0.path })
    }

    static func update(_ id: DatabaseRecord.ID, _ change: (inout DatabaseRecord) -> Void) {
        guard let old = records[id] else { return }
        var record = old
        change(&record)
        if record != old { store(record) }
    }

    /// Makes a new bookmark for a database that was opened or read again. One made before the file
    /// was replaced wouldn't find it once it's renamed.
    static func renew(_ id: DatabaseRecord.ID, at database: URL) {
        Task {
            guard let bookmark = await makeBookmark(for: database) else { return }
            update(id) { record in
                record.path = database.stableFilePath
                record.bookmark = bookmark
            }
        }
    }

    @concurrent private static func makeBookmark(for database: URL) async -> Data? { try? DatabaseLibrary.bookmark(for: database) }

    /// Where a database's bookmark leads now.
    static func locate(_ id: DatabaseRecord.ID) -> URL? {
        records[id]?.bookmark.flatMap { resolve($0, forAccess: true) }.flatMap { $0.exists ? $0 : nil }
    }

    /// Where a bookmark leads, without connecting to a disk or server it's on.
    private static func resolve(_ bookmark: Data, forAccess: Bool) -> URL? {
        var isStale = false
        var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        #if os(macOS)
        if forAccess { options.insert(.withSecurityScope) }
        #else
        if !forAccess { options.insert(.withoutImplicitStartAccessing) }
        #endif
        return try? URL(resolvingBookmarkData: bookmark, options: options, bookmarkDataIsStale: &isStale)
    }

    // MARK: Queries

    static func queryStore(for id: DatabaseRecord.ID) -> QueryStore {
        QueryStore(url: queries.appending(path: "\(id.uuidString).json"))
    }

    /// The queries of a database that isn't open, by its ``Foundation/URL/stableFilePath``.
    static func savedQueries(at path: String) -> [SavedQuery] {
        guard let record = records.records.first(where: { $0.path == path }) else { return [] }
        adoptQueries(of: record)
        return queryStore(for: record.id).load().queries
    }

    /// Takes over the queries from before there were records, which were kept by the database's path.
    private static func adoptQueries(of record: DatabaseRecord) {
        let store = queryStore(for: record.id)
        guard !store.url.exists else { return }
        try? FileManager.default.moveItem(at: earlierQueries(at: record.path), to: store.url)
    }

    private static func earlierQueries(at path: String) -> URL {
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return queries.appending(path: "\(digest).json")
    }
}
