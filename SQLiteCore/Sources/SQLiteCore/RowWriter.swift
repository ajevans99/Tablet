import Foundation
public import GRDB

/// A text format for rows, for copying and exporting.
public enum RowFormat: String, Sendable, Hashable, Codable, CaseIterable {
    /// Comma-separated values (RFC 4180): a header line of column names, CRLF line endings.
    case csv
    /// Tab-separated values, quoted like CSV, LF line endings; what spreadsheets paste.
    case tsv
    /// A JSON array with one object per row, keyed by column name.
    case json

    public var fileExtension: String { rawValue }
}

/// Writes rows as CSV, TSV or JSON.
///
/// Values keep their storage class wherever the format can say it:
///
/// | Value | CSV and TSV | JSON |
/// |---|---|---|
/// | NULL | empty field | `null` |
/// | empty TEXT | `""` | `""` |
/// | INTEGER, REAL | digits; REAL in the shortest form that reads back exactly | number |
/// | REAL ±infinity | `Inf`, `-Inf` (as SQLite prints them) | `9e999`, `-9e999` (as SQLite's JSON functions do) |
/// | TEXT | as is, quoted when it holds the separator, a quote or a line break | string |
/// | BLOB | uppercase hex | base64 string |
///
/// An unquoted empty field is NULL and a quoted one is an empty string, as in PostgreSQL's CSV.
/// JSON keys are the column names; a repeated name (possible in a view) gets `_2`, `_3`….
public struct RowWriter: Sendable {
    public let format: RowFormat
    public let columns: [String]
    /// Whether CSV and TSV start with a line of column names. JSON always has keys.
    public let includesHeader: Bool
    private let jsonKeys: [[UInt8]]

    public init(format: RowFormat, columns: [String], includesHeader: Bool = true) {
        self.format = format
        self.columns = columns
        self.includesHeader = includesHeader
        var used = Set<String>()
        var keys: [[UInt8]] = []
        for name in columns {
            var key = name
            var suffix = 2
            while used.contains(key) {
                key = "\(name)_\(suffix)"
                suffix += 1
            }
            used.insert(key)
            var bytes: [UInt8] = []
            Self.appendJSONString(key, to: &bytes)
            keys.append(bytes)
        }
        jsonKeys = keys
    }

    /// All of `rows` as one string, for the clipboard. No line break follows the last row.
    public func text(_ rows: [[DatabaseValue]]) -> String {
        var bytes: [UInt8] = []
        appendStart(to: &bytes)
        for (index, row) in rows.enumerated() {
            appendRow(row, index: index, to: &bytes)
        }
        appendEnd(rowCount: rows.count, to: &bytes)
        if format != .json {
            while let last = bytes.last, last == UInt8(ascii: "\n") || last == UInt8(ascii: "\r") {
                bytes.removeLast()
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: Streaming

    private var separator: UInt8 { format == .tsv ? UInt8(ascii: "\t") : UInt8(ascii: ",") }
    private var lineEnd: [UInt8] { format == .csv ? [13, 10] : [10] }

    func appendStart(to bytes: inout [UInt8]) {
        switch format {
        case .json:
            bytes.append(UInt8(ascii: "["))
        case .csv, .tsv:
            guard includesHeader else { return }
            for (index, name) in columns.enumerated() {
                if index > 0 { bytes.append(separator) }
                appendDelimitedText(name, to: &bytes)
            }
            bytes += lineEnd
        }
    }

    /// Appends one row. `index` is the row's position in the output, starting at 0.
    func appendRow(_ values: [DatabaseValue], index: Int, to bytes: inout [UInt8]) {
        switch format {
        case .json:
            bytes += index == 0 ? Array("\n  {".utf8) : Array(",\n  {".utf8)
            for (column, value) in values.enumerated() {
                if column > 0 { bytes += Array(", ".utf8) }
                bytes += jsonKeys[column]
                bytes += Array(": ".utf8)
                appendJSONValue(value, to: &bytes)
            }
            bytes.append(UInt8(ascii: "}"))
        case .csv, .tsv:
            for (column, value) in values.enumerated() {
                if column > 0 { bytes.append(separator) }
                appendDelimitedValue(value, to: &bytes)
            }
            bytes += lineEnd
        }
    }

    func appendEnd(rowCount: Int, to bytes: inout [UInt8]) {
        guard format == .json else { return }
        bytes += Array((rowCount == 0 ? "]\n" : "\n]\n").utf8)
    }

    // MARK: Delimited

    private func appendDelimitedValue(_ value: DatabaseValue, to bytes: inout [UInt8]) {
        switch value.storage {
        case .null:
            break
        case .int64(let number):
            bytes += Array(String(number).utf8)
        case .double(let number):
            // SQLite stores NaN as NULL, so it can't come back; treat one as NULL anyway.
            if !number.isNaN { bytes += Array(Self.realText(number, infinity: "Inf").utf8) }
        case .string(let text):
            appendDelimitedText(text, to: &bytes)
        case .blob(let data):
            Self.appendHex(data, to: &bytes)
        }
    }

    private func appendDelimitedText(_ text: String, to bytes: inout [UInt8]) {
        let separator = self.separator
        let utf8 = text.utf8
        let needsQuotes =
            utf8.isEmpty
            || utf8.contains { $0 == separator || $0 == UInt8(ascii: "\"") || $0 == 10 || $0 == 13 }
        guard needsQuotes else {
            bytes += utf8
            return
        }
        bytes.append(UInt8(ascii: "\""))
        for byte in utf8 {
            if byte == UInt8(ascii: "\"") { bytes.append(byte) }
            bytes.append(byte)
        }
        bytes.append(UInt8(ascii: "\""))
    }

    // MARK: JSON

    private func appendJSONValue(_ value: DatabaseValue, to bytes: inout [UInt8]) {
        switch value.storage {
        case .null:
            bytes += Array("null".utf8)
        case .int64(let number):
            bytes += Array(String(number).utf8)
        case .double(let number):
            bytes += Array((number.isNaN ? "null" : Self.realText(number, infinity: "9e999")).utf8)
        case .string(let text):
            Self.appendJSONString(text, to: &bytes)
        case .blob(let data):
            bytes.append(UInt8(ascii: "\""))
            bytes += Array(data.base64EncodedString().utf8)
            bytes.append(UInt8(ascii: "\""))
        }
    }

    static func appendJSONString(_ text: String, to bytes: inout [UInt8]) {
        let hex = Array("0123456789abcdef".utf8)
        bytes.append(UInt8(ascii: "\""))
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "\""): bytes += [92, 34]
            case UInt8(ascii: "\\"): bytes += [92, 92]
            case 10: bytes += [92, UInt8(ascii: "n")]
            case 13: bytes += [92, UInt8(ascii: "r")]
            case 9: bytes += [92, UInt8(ascii: "t")]
            case 0..<0x20: bytes += [92, UInt8(ascii: "u"), 48, 48, hex[Int(byte >> 4)], hex[Int(byte & 0xF)]]
            default: bytes.append(byte)
            }
        }
        bytes.append(UInt8(ascii: "\""))
    }

    // MARK: Values

    /// Swift's shortest round-tripping form ("640.0", "1e-05"), which is also valid JSON.
    private static func realText(_ number: Double, infinity: String) -> String {
        if number.isInfinite { return number < 0 ? "-" + infinity : infinity }
        return number.description
    }

    private static func appendHex(_ data: Data, to bytes: inout [UInt8]) {
        let digits = Array("0123456789ABCDEF".utf8)
        bytes.reserveCapacity(bytes.count + data.count * 2)
        for byte in data {
            bytes.append(digits[Int(byte >> 4)])
            bytes.append(digits[Int(byte & 0x0F)])
        }
    }
}
