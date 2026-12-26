import Foundation
import Testing

@testable import SQLiteCore

@Suite struct DatabaseRecordsTests {
    /// Files on disk, because what bookmarks do can't be made up.
    private final class Folder {
        let url = URL.temporaryDirectory.appending(path: "DatabaseRecordsTests-\(UUID().uuidString)").resolvingSymlinksInPath()
        var records = DatabaseRecords()

        init() throws { try FileManager.default.createDirectory(at: url.appending(path: "sub"), withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: url) }

        func path(_ name: String) -> String { url.appending(path: name).path(percentEncoded: false) }

        func remember(_ name: String) throws -> DatabaseRecord {
            try Data("a".utf8).write(to: url.appending(path: name))
            let record = DatabaseRecord(path: path(name), bookmark: try url.appending(path: name).bookmarkData())
            records.save(record)
            return record
        }

        func move(_ name: String, to other: String) throws { try FileManager.default.moveItem(atPath: path(name), toPath: path(other)) }

        func find(_ name: String) -> DatabaseRecord.ID? {
            records.record(at: path(name), exists: FileManager.default.fileExists(atPath:)) { bookmark in
                var isStale = false
                return (try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale))?.resolvingSymlinksInPath()
                    .path(percentEncoded: false)
            }?.id
        }
    }

    @Test func followsAFileThatsRenamedOrMoved() throws {
        let folder = try Folder()
        let (first, second) = (try folder.remember("a.db"), try folder.remember("b.db"))
        try folder.move("a.db", to: "renamed.db")
        try folder.move("b.db", to: "sub/b.db")
        #expect(folder.find("renamed.db") == first.id)
        #expect(folder.find("sub/b.db") == second.id)
    }

    @Test func knowsAReplacedFileByItsPathAndNotACopy() throws {
        let folder = try Folder()
        let record = try folder.remember("a.db")
        try Data("b".utf8).write(to: folder.url.appending(path: "a.db"), options: .atomic)
        #expect(folder.find("a.db") == record.id)
        try FileManager.default.copyItem(atPath: folder.path("a.db"), toPath: folder.path("copy.db"))
        #expect(folder.find("copy.db") == nil)
    }

    @Test func makesRoomWithoutLosingWork() {
        var records = DatabaseRecords()
        let written = DatabaseRecord(path: "/written", used: .distantPast, holdsWork: true)
        records.save(written)
        var removed: [String] = []
        for index in 0..<(DatabaseRecords.limit + 1) {
            removed += records.save(DatabaseRecord(path: "/\(index)", used: Date(timeIntervalSince1970: Double(index)))).map(\.path)
        }
        #expect(removed == ["/0", "/1"])
        #expect(records[written.id] == written)
    }
}
