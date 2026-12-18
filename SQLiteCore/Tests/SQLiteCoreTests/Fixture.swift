import Foundation
import GRDB
import Testing

@testable import SQLiteCore

/// A throwaway database file built with a normal read-write GRDB connection.
struct Fixture {
    let directory: URL
    let url: URL

    init(name: String = "fixture.sqlite", _ setup: (Database) throws -> Void) throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "SQLiteCoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appending(path: name)
        let writer = try DatabaseQueue(path: url.path)
        try writer.write(setup)
        try writer.close()
    }

    func open(_ mode: OpenMode = .readOnly) throws -> SQLiteDatabase {
        try SQLiteDatabase(url: url, mode: mode)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

extension SQLiteDatabase {
    func table(_ name: String) async throws -> TableDescription {
        let schema = try await schema()
        let summary = try #require(schema.all.first { $0.name == name })
        return try await describe(summary)
    }

    /// Reads every row through the browser, page by page, the way a grid scrolls.
    func browseAll(_ query: BrowseQuery, pageSize: Int) async throws -> [[Cell]] {
        let browser = TableBrowser(database: self, query: query, pageSize: pageSize)
        var rows: [[Cell]] = []
        var index = 0
        while true {
            let page = try await browser.loadPage(index)
            rows += page.rows
            if page.rows.count < pageSize { break }
            index += 1
        }
        return rows
    }
}

func ints(_ rows: [[Cell]], column: Int = 0) -> [Int64?] {
    rows.map { row in
        if case .int64(let v) = row[column].value.storage { v } else { nil }
    }
}
