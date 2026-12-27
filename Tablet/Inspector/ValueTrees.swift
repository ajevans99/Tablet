import Foundation

/// A node of a JSON or property-list tree shown in the inspector.
nonisolated struct TreeNode: Identifiable, Sendable {
    enum Kind: Sendable {
        case object, array, string, number, boolean, null, data, date
    }

    var id: Int
    /// The key, `[index]` for array elements, or empty for the root.
    var key: String
    var kind: Kind
    /// The scalar value, or a count such as "3 items" for containers.
    var value: String
    var children: [TreeNode]?

    var symbolName: String {
        switch kind {
        case .object: "curlybraces"
        case .array: "square.stack"
        case .string: "textformat"
        case .number: "number"
        case .boolean: "checkmark.square"
        case .null: "circle.slash"
        case .data: "shippingbox"
        case .date: "calendar"
        }
    }
}

/// Builds trees with a node budget, so a huge document can't stall the inspector.
nonisolated struct TreeBuilder {
    static let nodeLimit = 20_000
    private(set) var count = 0
    private(set) var isTruncated = false

    mutating func node(key: String, kind: TreeNode.Kind, value: String, children: [TreeNode]? = nil) -> TreeNode {
        count += 1
        return TreeNode(id: count, key: key, kind: kind, value: value, children: children?.isEmpty == true ? nil : children)
    }

    var hasBudget: Bool { count < Self.nodeLimit }

    mutating func markTruncated() { isTruncated = true }

    static func itemCount(_ n: Int, kind: TreeNode.Kind) -> String {
        kind == .object ? (n == 1 ? "1 key" : "\(n) keys") : (n == 1 ? "1 item" : "\(n) items")
    }
}

/// A JSON parser that keeps object keys in document order, which `JSONSerialization` doesn't.
nonisolated struct JSONTreeParser {
    private let bytes: [UInt8]
    private var index = 0
    private var builder = TreeBuilder()
    private static let maxDepth = 256

    /// The tree for `text` if it's a JSON object or array, and whether nodes were left out.
    static func parse(_ text: String) -> (root: TreeNode, isTruncated: Bool)? {
        let trimmed = text.drop { $0.isWhitespace }
        guard trimmed.first == "{" || trimmed.first == "[" else { return nil }
        var parser = JSONTreeParser(bytes: Array(text.utf8))
        guard let root = parser.parseDocument() else { return nil }
        return (root, parser.builder.isTruncated)
    }

    private init(bytes: [UInt8]) { self.bytes = bytes }

    private mutating func parseDocument() -> TreeNode? {
        guard let root = parseValue(key: "", depth: 0) else { return nil }
        skipWhitespace()
        return index == bytes.count ? root : nil
    }

    private mutating func skipWhitespace() {
        while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
    }

    private mutating func parseValue(key: String, depth: Int) -> TreeNode? {
        skipWhitespace()
        guard index < bytes.count, depth < Self.maxDepth else { return nil }
        switch bytes[index] {
        case UInt8(ascii: "{"): return parseContainer(key: key, depth: depth, isObject: true)
        case UInt8(ascii: "["): return parseContainer(key: key, depth: depth, isObject: false)
        case UInt8(ascii: "\""):
            guard let string = parseString() else { return nil }
            return builder.node(key: key, kind: .string, value: string)
        case UInt8(ascii: "t"): return parseLiteral("true", key: key, kind: .boolean)
        case UInt8(ascii: "f"): return parseLiteral("false", key: key, kind: .boolean)
        case UInt8(ascii: "n"): return parseLiteral("null", key: key, kind: .null)
        default: return parseNumber(key: key)
        }
    }

    private mutating func parseContainer(key: String, depth: Int, isObject: Bool) -> TreeNode? {
        let close = UInt8(ascii: isObject ? "}" : "]")
        index += 1
        var children: [TreeNode] = []
        var total = 0
        skipWhitespace()
        if index < bytes.count, bytes[index] == close {
            index += 1
        } else {
            while true {
                var childKey = "[\(total)]"
                if isObject {
                    skipWhitespace()
                    guard index < bytes.count, bytes[index] == UInt8(ascii: "\""), let name = parseString() else { return nil }
                    childKey = name
                    skipWhitespace()
                    guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { return nil }
                    index += 1
                }
                guard let child = parseValue(key: childKey, depth: depth + 1) else { return nil }
                total += 1
                if builder.hasBudget {
                    children.append(child)
                } else {
                    builder.markTruncated()
                }
                skipWhitespace()
                guard index < bytes.count else { return nil }
                if bytes[index] == UInt8(ascii: ",") {
                    index += 1
                } else if bytes[index] == close {
                    index += 1
                    break
                } else {
                    return nil
                }
            }
        }
        let kind: TreeNode.Kind = isObject ? .object : .array
        return builder.node(key: key, kind: kind, value: TreeBuilder.itemCount(total, kind: kind), children: children)
    }

    private mutating func parseLiteral(_ literal: String, key: String, kind: TreeNode.Kind) -> TreeNode? {
        let utf8 = Array(literal.utf8)
        guard index + utf8.count <= bytes.count, Array(bytes[index..<index + utf8.count]) == utf8 else { return nil }
        index += utf8.count
        return builder.node(key: key, kind: kind, value: literal)
    }

    private mutating func parseNumber(key: String) -> TreeNode? {
        let start = index
        while index < bytes.count, "+-0123456789.eE".utf8.contains(bytes[index]) { index += 1 }
        let text = String(decoding: bytes[start..<index], as: UTF8.self)
        guard !text.isEmpty, Double(text) != nil else { return nil }
        return builder.node(key: key, kind: .number, value: text)
    }

    private mutating func parseString() -> String? {
        index += 1
        var scalars = String.UnicodeScalarView()
        var runStart = index
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\"") {
                scalars.append(contentsOf: String(decoding: bytes[runStart..<index], as: UTF8.self).unicodeScalars)
                index += 1
                return String(scalars)
            }
            if byte < 0x20 { return nil }
            guard byte == UInt8(ascii: "\\") else {
                index += 1
                continue
            }
            scalars.append(contentsOf: String(decoding: bytes[runStart..<index], as: UTF8.self).unicodeScalars)
            index += 1
            guard index < bytes.count else { return nil }
            let escape = bytes[index]
            index += 1
            switch escape {
            case UInt8(ascii: "\""): scalars.append("\"")
            case UInt8(ascii: "\\"): scalars.append("\\")
            case UInt8(ascii: "/"): scalars.append("/")
            case UInt8(ascii: "b"): scalars.append("\u{08}")
            case UInt8(ascii: "f"): scalars.append("\u{0C}")
            case UInt8(ascii: "n"): scalars.append("\n")
            case UInt8(ascii: "r"): scalars.append("\r")
            case UInt8(ascii: "t"): scalars.append("\t")
            case UInt8(ascii: "u"):
                guard var code = hex4() else { return nil }
                if (0xD800..<0xDC00).contains(code), index + 1 < bytes.count, bytes[index] == UInt8(ascii: "\\"),
                    bytes[index + 1] == UInt8(ascii: "u")
                {
                    index += 2
                    guard let low = hex4(), (0xDC00..<0xE000).contains(low) else { return nil }
                    code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                }
                scalars.append(Unicode.Scalar(code) ?? "\u{FFFD}")
            default: return nil
            }
            runStart = index
        }
        return nil
    }

    private mutating func hex4() -> UInt32? {
        guard index + 4 <= bytes.count, let code = UInt32(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16)
        else { return nil }
        index += 4
        return code
    }
}

/// Converts a decoded property list into a tree, sorting dictionary keys.
nonisolated enum PropertyListTree {
    static func make(_ data: Data) -> (root: TreeNode, isTruncated: Bool)? {
        guard let object = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return nil }
        var builder = TreeBuilder()
        let root = node(object, key: "", builder: &builder)
        return (root, builder.isTruncated)
    }

    private static func node(_ object: Any, key: String, builder: inout TreeBuilder) -> TreeNode {
        switch object {
        case let dictionary as [String: Any]:
            var children: [TreeNode] = []
            for name in dictionary.keys.sorted() {
                guard builder.hasBudget, let value = dictionary[name] else {
                    builder.markTruncated()
                    break
                }
                children.append(node(value, key: name, builder: &builder))
            }
            return builder.node(key: key, kind: .object, value: TreeBuilder.itemCount(dictionary.count, kind: .object), children: children)
        case let array as [Any]:
            var children: [TreeNode] = []
            for (offset, element) in array.enumerated() {
                guard builder.hasBudget else {
                    builder.markTruncated()
                    break
                }
                children.append(node(element, key: "[\(offset)]", builder: &builder))
            }
            return builder.node(key: key, kind: .array, value: TreeBuilder.itemCount(array.count, kind: .array), children: children)
        case let string as String:
            return builder.node(key: key, kind: .string, value: string)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return builder.node(key: key, kind: .boolean, value: number.boolValue ? "true" : "false")
            }
            return builder.node(key: key, kind: .number, value: number.stringValue)
        case let date as Date:
            return builder.node(key: key, kind: .date, value: date.formatted(date: .abbreviated, time: .standard))
        case let data as Data:
            return builder.node(key: key, kind: .data, value: data.count.formatted(.byteCount(style: .file)))
        default:
            return builder.node(key: key, kind: .string, value: String(describing: object))
        }
    }
}

/// A classic hex dump with an ASCII column.
nonisolated enum HexDump {
    /// Narrow lines have short offsets, which are enough for ``InspectedValue/hexLimit``.
    private static func offsetDigits(bytesPerLine: Int) -> Int { bytesPerLine < 16 ? 4 : 8 }

    /// The number of characters in a line.
    static func lineLength(bytesPerLine: Int) -> Int {
        offsetDigits(bytesPerLine: bytesPerLine) + 2 + bytesPerLine * 3 + (bytesPerLine > 8 ? 1 : 0) + 3 + bytesPerLine
    }

    static func make(_ data: Data, bytesPerLine: Int = 16) -> String {
        let digits = Array("0123456789abcdef".utf8)
        let separator = Array(" │ ".utf8)
        var out: [UInt8] = []
        out.reserveCapacity((data.count / bytesPerLine + 1) * (lineLength(bytesPerLine: bytesPerLine) + 3))
        let bytes = [UInt8](data)
        var offset = 0
        while offset < bytes.count {
            for shift in stride(from: offsetDigits(bytesPerLine: bytesPerLine) * 4 - 4, through: 0, by: -4) {
                out.append(digits[(offset >> shift) & 0xF])
            }
            out.append(contentsOf: [0x20, 0x20])
            let line = bytes[offset..<min(offset + bytesPerLine, bytes.count)]
            for position in 0..<bytesPerLine {
                if position == 8 { out.append(0x20) }
                if position < line.count {
                    let byte = line[line.startIndex + position]
                    out.append(digits[Int(byte >> 4)])
                    out.append(digits[Int(byte & 0xF)])
                } else {
                    out.append(contentsOf: [0x20, 0x20])
                }
                out.append(0x20)
            }
            out.append(contentsOf: separator)
            for byte in line { out.append((0x20..<0x7F).contains(byte) ? byte : UInt8(ascii: ".")) }
            out.append(0x0A)
            offset += bytesPerLine
        }
        return String(decoding: out, as: UTF8.self)
    }
}
