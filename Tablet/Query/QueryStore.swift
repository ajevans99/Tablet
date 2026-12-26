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

/// The queries and history of one database, in a JSON file in the app's container, never in the
/// database. ``DatabaseMemory`` says which file.
nonisolated struct QueryStore {
    struct Contents: Codable, Equatable {
        var queries: [SavedQuery] = []
        var history: [QueryHistoryEntry] = []
    }

    static let historyLimit = 200

    let url: URL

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
