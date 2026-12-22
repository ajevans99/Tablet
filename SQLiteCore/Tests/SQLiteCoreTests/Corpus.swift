import Foundation
import GRDB
import Testing

@testable import SQLiteCore

/// The odd-case databases written by `Scripts/generate-corpus.sh`, generated once per test run
/// into a temporary directory. Tests only read these files; ``Corpus/copy()`` gives a private
/// copy to tests that check what browsing does to the files.
enum Corpus {
    static let script = URL(filePath: #filePath)
        .deletingLastPathComponent()  // SQLiteCoreTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // SQLiteCore
        .deletingLastPathComponent()  // repository root
        .appending(path: "Scripts/generate-corpus.sh")

    struct GenerationFailed: Error, CustomStringConvertible {
        var status: Int32
        var output: String
        var description: String { "generate-corpus.sh exited with \(status): \(output)" }
    }

    private static let generated: Result<URL, any Error> = Result {
        let directory = try makeTemporaryDirectory("Corpus")
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        // -x traces each command to the output, which is shown only if generation fails.
        process.arguments = ["-x", script.path(percentEncoded: false), directory.path(percentEncoded: false)]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw GenerationFailed(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
        }
        return directory
    }

    static var directory: URL {
        get throws { try generated.get() }
    }

    /// Whether the corpus has the fixtures that need virtual-table module `module`. The generator
    /// leaves them out when its sqlite3 tool lacks the module, and lists it in `SKIPPED-MODULES`.
    /// Returns true when generation failed, so the test runs and reports that failure.
    static func includes(module: String) -> Bool {
        guard let directory = try? directory else { return true }
        let skipped = (try? String(contentsOf: directory.appending(path: "SKIPPED-MODULES"), encoding: .utf8)) ?? ""
        return !skipped.split(separator: "\n").contains { $0 == module }
    }

    static func url(_ name: String) throws -> URL {
        try directory.appending(path: name)
    }

    static func open(_ name: String, mode: OpenMode = .readOnly) throws -> SQLiteDatabase {
        try SQLiteDatabase(url: url(name), mode: mode)
    }

    /// Copies the whole corpus, sidecars included, into a new directory the caller owns.
    static func copy() throws -> URL {
        let destination = try makeTemporaryDirectory("CorpusCopy")
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)) {
            try FileManager.default.copyItem(at: directory.appending(path: name), to: destination.appending(path: name))
        }
        return destination
    }

    private static func makeTemporaryDirectory(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "SQLiteCoreTests-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

extension SQLiteDatabase {
    /// Runs `sql` directly (bypassing the browser) to compute the expected result of a browse.
    func expected(_ sql: String) async throws -> [DatabaseValue] {
        try await queue.read { db in try DatabaseValue.fetchAll(db, sql: sql) }
    }
}
