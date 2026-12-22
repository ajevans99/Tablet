import CryptoKit
import Foundation
import SQLiteCore

/// Column widths set by hand, per table, kept in the app's user defaults and never in the
/// database. Columns nobody resized are sized to their content each time, so only the widths
/// a user chose are stored. Past ``limit`` tables, the ones changed longest ago are forgotten.
@MainActor
final class ColumnWidthStore {
    static let shared = ColumnWidthStore(defaults: .standard)
    static let defaultsKey = "ColumnWidths"
    static let limit = 500

    private struct Entry: Codable {
        var widths: [String: Double]
        var changed: Date
    }

    private let defaults: UserDefaults
    private lazy var entries: [String: Entry] = load()

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The saved widths of `table`'s columns, by column name.
    func widths(database: URL, table: TableRef) -> [String: CGFloat] {
        entries[Self.key(database: database, table: table)]?.widths.mapValues { CGFloat($0) } ?? [:]
    }

    /// Records widths a user set, keeping those of the table's other columns.
    func save(_ widths: [String: CGFloat], database: URL, table: TableRef) {
        guard !widths.isEmpty else { return }
        let key = Self.key(database: database, table: table)
        var entry = entries[key] ?? Entry(widths: [:], changed: .now)
        for (column, width) in widths { entry.widths[column] = Double(width.rounded()) }
        entry.changed = .now
        entries[key] = entry
        if entries.count > Self.limit {
            let oldest = entries.sorted { $0.value.changed < $1.value.changed }.prefix(entries.count - Self.limit)
            for (key, _) in oldest { entries[key] = nil }
        }
        if let data = try? PropertyListEncoder().encode(entries) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    private func load() -> [String: Entry] {
        guard let data = defaults.data(forKey: Self.defaultsKey) else { return [:] }
        return (try? PropertyListDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }

    /// A digest of the file's path and the table's name: stable while the file stays put, and it
    /// keeps the paths of opened databases out of the preferences file.
    private static func key(database: URL, table: TableRef) -> String {
        let identity = [database.standardizedFileURL.path, table.schema, table.name].joined(separator: "\u{1F}")
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
