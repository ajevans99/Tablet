import Foundation
public import GRDB

/// SQLite's five storage classes.
public enum StorageClass: String, Sendable, Hashable, Codable, CaseIterable {
    case null = "NULL"
    case integer = "INTEGER"
    case real = "REAL"
    case text = "TEXT"
    case blob = "BLOB"
}

extension DatabaseValue {
    public var storageClass: StorageClass {
        switch storage {
        case .null: .null
        case .int64: .integer
        case .double: .real
        case .string: .text
        case .blob: .blob
        }
    }
}

/// One grid cell, preserving the value's storage class exactly as SQLite stored it.
///
/// Browsing never loads unbounded payloads: TEXT is fetched as a prefix and large BLOBs are
/// fetched as an empty BLOB plus their size (SQLite answers `length()` of a BLOB from the
/// record header, without reading overflow pages). `value` keeps the original storage class
/// in both cases; `length` and `isTruncated` describe what was left out.
public struct Cell: Sendable, Hashable {
    public var value: DatabaseValue
    /// Full length of a TEXT (Unicode scalars, as SQLite counts characters) or BLOB (bytes)
    /// value. `nil` for other storage classes.
    public var length: Int?
    /// Whether `value` holds only part of the stored TEXT or BLOB.
    public var isTruncated: Bool

    public init(value: DatabaseValue, length: Int? = nil) {
        self.value = value
        self.length = length
        switch value.storage {
        case .string(let string):
            isTruncated = (length ?? 0) > string.unicodeScalars.count
        case .blob(let data):
            isTruncated = (length ?? 0) > data.count
        case .null, .int64, .double:
            isTruncated = false
        }
    }

    public var storageClass: StorageClass { value.storageClass }
}
