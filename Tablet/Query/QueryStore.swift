import CryptoKit
import Foundation

/// A query someone wrote, kept with the database's other queries between launches.
nonisolated struct SavedQuery: Codable, Hashable, Identifiable {
    var id: UUID
    var name: String
    var sql: String
}

/// A statement that was run, for the History menu.
nonisolated struct QueryHistoryEntry: Codable, Hashable, Identifiable {
    var id = UUID()
    var sql: String
    var date: Date
}

/// The queries and history of one database file, in a JSON file in the app's container, never
/// in the database. Files are named by a digest of the database's path, which keeps paths out
/// of the file names, so a database's queries stay with it while the file stays put.
nonisolated struct QueryStore {
    struct Contents: Codable, Equatable {
        var queries: [SavedQuery] = []
        var history: [QueryHistoryEntry] = []
    }

    static let historyLimit = 200

    let url: URL

    init(database: URL, directory: URL? = nil) {
        let directory =
            directory
            ?? URL.applicationSupportDirectory.appending(path: "Tablet/Queries", directoryHint: .isDirectory)
        let digest = SHA256.hash(data: Data(database.stableFilePath.utf8)).map { String(format: "%02x", $0) }.joined()
        url = directory.appending(path: "\(digest).json")
    }

    func load() -> Contents {
        guard let data = try? Data(contentsOf: url) else { return Contents() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Contents.self, from: data)) ?? Contents()
    }

    func save(_ contents: Contents) {
        do {
            if contents.queries.isEmpty, contents.history.isEmpty {
                try? FileManager.default.removeItem(at: url)
                return
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(contents).write(to: url, options: .atomic)
        } catch {
            Telemetry.report("QUERY_SAVE_FAILED", ["error": error.localizedDescription])
        }
    }
}
