import Foundation
import SQLiteCore

/// What the SQL editor completes: the identifier being typed, the name before its `.`, and the
/// statement it's in.
struct SQLCompletionContext {
    var partial: String
    var qualifier: String?
    var statement: String

    /// The context of the identifier in `range` of `string`.
    init(range: NSRange, in string: String) {
        let text = string as NSString
        partial = text.substring(with: range)
        qualifier = Self.qualifier(before: range.location, in: text)
        let caret = Range(NSRange(location: range.location, length: 0), in: string)?.lowerBound ?? string.endIndex
        statement = SQLScript.statement(at: caret, in: string).map { String(string[$0]) } ?? string
    }

    func candidates(from provider: (String, String?, String) -> [String]) -> [String] {
        provider(partial, qualifier, statement)
    }

    /// The identifier ending at `caret`, with its opening `"` if it has one.
    static func partialRange(endingAt caret: Int, in text: NSString) -> NSRange {
        var start = caret
        while start > 0, isIdentifierUnit(text.character(at: start - 1)) { start -= 1 }
        if start > 0, text.character(at: start - 1) == 0x22 { start -= 1 }
        return NSRange(location: start, length: caret - start)
    }

    /// The name just before a `.` at `location`: `orders` in `orders.id`, or `order items` in
    /// `"order items".id`.
    static func qualifier(before location: Int, in text: NSString) -> String? {
        var end = location
        if end > 0, text.character(at: end - 1) == 0x22 { end -= 1 }  // `"` opening the partial
        guard end > 0, text.character(at: end - 1) == 0x2E else { return nil }
        end -= 1
        var start = end
        if start > 0, text.character(at: start - 1) == 0x22 {
            start -= 1
            while start > 0, text.character(at: start - 1) != 0x22 { start -= 1 }
            guard start > 0 else { return nil }
            return text.substring(with: NSRange(location: start, length: end - 1 - start))
        }
        while start > 0, isIdentifierUnit(text.character(at: start - 1)) { start -= 1 }
        return start < end ? text.substring(with: NSRange(location: start, length: end - start)) : nil
    }

    private static func isIdentifierUnit(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return scalar == "_" || scalar == "$" || scalar.properties.isAlphabetic || ("0"..."9").contains(scalar)
    }
}
