import Foundation
public import GRDB

extension ForeignKeyInfo {
    /// The columns of `destination` this key refers to, in the order of ``originColumns`` and
    /// spelled as `destination` spells them: the ones it names, or the destination's primary key for a key declared without them
    /// (`REFERENCES authors`). `nil` when they don't match up (SQLite calls that a "foreign key
    /// mismatch"), for example a key without columns to a table without a primary key.
    public func resolvedDestinationColumns(in destination: TableDescription) -> [String]? {
        let primaryKey = destination.columns.filter { $0.primaryKeyPosition > 0 }
            .sorted { $0.primaryKeyPosition < $1.primaryKeyPosition }
            .map(\.name)
        var keys = primaryKey.makeIterator()
        var resolved: [String] = []
        for column in destinationColumns {
            guard let name = column ?? keys.next(),
                let match = destination.columns.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })
            else { return nil }
            resolved.append(match.name)
        }
        return resolved.count == originColumns.count ? resolved : nil
    }

    /// Filters that find the row in `destination` that a row's key refers to. `values` are the
    /// row's values for ``originColumns``, in order, in full. Each is compared as it was stored,
    /// with the destination column's affinity, as SQLite compares a foreign key: `'00123'` stays
    /// text and a BLOB key compares bytes.
    ///
    /// `nil` when a value is NULL (a key with a NULL in it refers to no row) or the destination's
    /// columns can't be resolved.
    public func filters(matching values: [DatabaseValue], in destination: TableDescription) -> [Filter]? {
        guard values.count == originColumns.count, let columns = resolvedDestinationColumns(in: destination) else { return nil }
        var filters: [Filter] = []
        for (column, value) in zip(columns, values) {
            guard let filter = Filter(column: column, equalTo: value) else { return nil }
            filters.append(filter)
        }
        return filters
    }
}

extension Data {
    /// Lowercase hexadecimal digits, two per byte.
    var hexDigits: String {
        let digits = Array("0123456789abcdef".utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count * 2)
        for byte in self {
            bytes.append(digits[Int(byte >> 4)])
            bytes.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Bytes from hexadecimal digits (either case); `nil` if `hexDigits` isn't pairs of them.
    init?(hexDigits: String) {
        let utf8 = Array(hexDigits.utf8)
        guard utf8.count.isMultiple(of: 2) else { return nil }
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): c - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): c - UInt8(ascii: "a") + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): c - UInt8(ascii: "A") + 10
            default: nil
            }
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(utf8.count / 2)
        var index = 0
        while index < utf8.count {
            guard let high = nibble(utf8[index]), let low = nibble(utf8[index + 1]) else { return nil }
            bytes.append(high << 4 | low)
            index += 2
        }
        self.init(bytes)
    }
}
