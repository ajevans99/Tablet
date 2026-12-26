import Foundation

/// What an app remembers about a database file between launches.
public struct DatabaseRecord: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public var path: String
    /// Finds the file after it's renamed or moved.
    public var bookmark: Data?
    public var used: Date
    /// Whether losing the record loses someone's work, such as queries they wrote.
    public var holdsWork = false
    /// What the window showed, as the app encodes it.
    public var window: Data?

    public init(id: UUID = UUID(), path: String, bookmark: Data? = nil, used: Date = .now, holdsWork: Bool = false) {
        self.id = id
        self.path = path
        self.bookmark = bookmark
        self.used = used
        self.holdsWork = holdsWork
    }
}

/// The databases an app remembers, most of them by where they are.
///
/// A database is found by its path. If there's no record for that, it may have been renamed or
/// moved, and then a record whose own file is gone has a bookmark that leads to it. Neither is
/// enough by itself: a path doesn't follow a file, and a bookmark can lose one that was replaced.
public struct DatabaseRecords: Codable, Sendable, Hashable {
    public static let limit = 300
    public private(set) var records: [DatabaseRecord] = []

    public init() {}

    /// - Parameters:
    ///   - exists: Whether there's a file at a path.
    ///   - resolve: Where a bookmark leads now, or `nil` if it leads nowhere.
    public func record(at path: String, exists: (String) -> Bool, resolve: (Data) -> String?) -> DatabaseRecord? {
        if let record = records.first(where: { $0.path == path }) { return record }
        return records.first { record in
            guard let bookmark = record.bookmark, !exists(record.path) else { return false }
            return resolve(bookmark) == path
        }
    }

    public subscript(id: DatabaseRecord.ID) -> DatabaseRecord? { records.first { $0.id == id } }

    /// Adds a record or replaces it, and any other for the same path.
    ///
    /// - Returns: The records that made room for it. Those that hold work are kept however old they
    ///   are, unless another took their path.
    @discardableResult
    public mutating func save(_ record: DatabaseRecord) -> [DatabaseRecord] {
        var removed = records.filter { $0.id != record.id && $0.path == record.path }
        records.removeAll { $0.id == record.id || $0.path == record.path }
        records.append(record)
        while records.count > Self.limit,
            let oldest = records.filter({ !$0.holdsWork && $0.id != record.id }).min(by: { $0.used < $1.used })
        {
            records.removeAll { $0.id == oldest.id }
            removed.append(oldest)
        }
        return removed
    }
}
