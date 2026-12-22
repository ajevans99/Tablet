import Foundation

/// Facts read straight from the 100-byte SQLite file header, without opening a connection.
///
/// Reading the header first lets callers reject non-SQLite files with a clear error and know
/// whether a database is in WAL mode (and therefore needs its `-wal`/`-shm` sidecars) before
/// SQLite touches anything.
public struct DatabaseFileHeader: Sendable, Hashable {
    public static let size = 100
    public static let magic: [UInt8] = Array("SQLite format 3\0".utf8)

    public enum TextEncoding: UInt32, Sendable {
        case utf8 = 1
        case utf16le = 2
        case utf16be = 3
    }

    /// Page size in bytes.
    public var pageSize: Int
    /// File format write version: 1 for rollback journal, 2 for WAL.
    public var writeVersion: UInt8
    /// File format read version: 1 for rollback journal, 2 for WAL.
    public var readVersion: UInt8
    /// "In-header database size" in pages. Only trustworthy when `isPageCountValid`.
    public var pageCount: UInt32
    public var isPageCountValid: Bool
    public var textEncoding: TextEncoding?
    public var userVersion: UInt32
    public var applicationID: UInt32

    /// Whether the database was last written in WAL mode.
    public var isWAL: Bool { writeVersion == 2 || readVersion == 2 }

    public init(bytes: some Collection<UInt8>) throws(SQLiteCoreError) {
        let b = Array(bytes.prefix(Self.size))
        guard b.count == Self.size, Array(b[0..<16]) == Self.magic else {
            throw .notADatabase
        }
        func u16(_ o: Int) -> UInt32 { UInt32(b[o]) << 8 | UInt32(b[o + 1]) }
        func u32(_ o: Int) -> UInt32 { UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3]) }

        let rawPageSize = u16(16)
        pageSize = rawPageSize == 1 ? 65_536 : Int(rawPageSize)
        guard pageSize >= 512, pageSize.nonzeroBitCount == 1 else { throw .notADatabase }
        writeVersion = b[18]
        readVersion = b[19]
        pageCount = u32(28)
        // The in-header size is valid only if it is non-zero and the "version-valid-for"
        // number matches the file change counter.
        isPageCountValid = pageCount > 0 && u32(24) == u32(92)
        textEncoding = TextEncoding(rawValue: u32(56))
        userVersion = u32(60)
        applicationID = u32(68)
    }

    /// Reads the header of the file at `url`.
    public init(contentsOf url: URL) throws(SQLiteCoreError) {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw .cannotRead(url: url, underlying: error.localizedDescription)
        }
        defer { try? handle.close() }
        let data: Data?
        do {
            data = try handle.read(upToCount: Self.size)
        } catch {
            throw .cannotRead(url: url, underlying: error.localizedDescription)
        }
        try self.init(bytes: data ?? Data())
    }
}

public enum SQLiteCoreError: Error, Sendable, Hashable, LocalizedError {
    case notADatabase
    case cannotRead(url: URL, underlying: String)
    case unknownTable(String)

    public var errorDescription: String? {
        switch self {
        case .notADatabase:
            "The file is not an SQLite database."
        case .cannotRead(let url, let underlying):
            "“\(url.lastPathComponent)” couldn’t be read. \(underlying)"
        case .unknownTable(let name):
            "The table “\(name)” no longer exists."
        }
    }
}
