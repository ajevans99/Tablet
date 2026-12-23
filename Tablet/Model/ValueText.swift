import Foundation
import GRDB
import SQLiteCore

// The app imports GRDB only to switch over `DatabaseValue.storage` (see
// docs/decisions/0002-sqlitecore-public-api.md, rule 1): here and in CellContent.swift.

nonisolated extension DatabaseValue {
    /// The value as typed into a filter: numbers and text as they are; `nil` for NULL and BLOBs,
    /// which a text filter can't match.
    var filterText: String? {
        switch storage {
        case .null, .blob: nil
        case .int64(let value): String(value)
        case .double(let value): value.description
        case .string(let value): value
        }
    }

    /// The value as plain text for copying and the inspector: BLOBs as hex.
    var plainText: String {
        switch storage {
        case .null: "NULL"
        case .int64(let value): String(value)
        case .double(let value): value.description
        case .string(let value): value
        case .blob(let data): data.hexString
        }
    }

    /// The value as Copy Cell puts it on the clipboard: like ``plainText``, but NULL copies as
    /// nothing, as it does in copied rows.
    var copyText: String {
        if case .null = storage { "" } else { plainText }
    }

    var integerValue: Int64? {
        if case .int64(let value) = storage { value } else { nil }
    }

    var doubleValue: Double? {
        switch storage {
        case .int64(let value): Double(value)
        case .double(let value): value
        default: nil
        }
    }

    var stringValue: String? {
        if case .string(let value) = storage { value } else { nil }
    }

    var dataValue: Data? {
        if case .blob(let value) = storage { value } else { nil }
    }
}

nonisolated extension Data {
    var hexString: String {
        let digits = Array("0123456789ABCDEF".utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count * 2)
        for byte in self {
            bytes.append(digits[Int(byte >> 4)])
            bytes.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

nonisolated extension Cell {
    /// The value on one line, as a list of values shows it: text cut like the grid's, a BLOB as
    /// its first bytes in hex, and its size when there's more. NULL and empty text are
    /// placeholders, which show dimmed.
    var lineText: (text: String, isPlaceholder: Bool) {
        switch value.storage {
        case .null: (String(localized: "NULL"), true)
        case .int64(let value): (String(value), false)
        case .double(let value): (value.description, false)
        case .string(let string) where string.isEmpty && !isTruncated: (String(localized: "Empty"), true)
        case .string(let string): (CellFormatter.singleLine(string, truncated: isTruncated), false)
        case .blob(let data) where data.count <= 16 && !isTruncated:
            ("x'\(data.hexString)'", false)
        case .blob(let data):
            ("x'\(data.prefix(16).hexString)…' · \(Int64(length ?? data.count).formatted(.byteCount(style: .file)))", false)
        }
    }
}
