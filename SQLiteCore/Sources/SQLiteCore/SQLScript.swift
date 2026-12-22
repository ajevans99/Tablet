/// Reads the statements in SQL someone wrote, for running the one under the cursor.
///
/// A small scanner, not a parser: semicolons end statements except inside strings, quoted names
/// and comments. The body of a `CREATE TRIGGER` is split at its semicolons, which doesn't
/// matter for a read-only browser that never runs one.
public enum SQLScript {
    /// The statements in `sql`, each trimmed of whitespace and without its `;`. Pieces with only
    /// whitespace or comments are left out.
    public static func statements(in sql: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start: String.Index?
        var end = sql.startIndex
        scan(sql) { piece, range in
            switch piece {
            case .separator:
                if let first = start { ranges.append(first..<end) }
                start = nil
            case .whitespace:
                break
            case .comment, .content:
                if start == nil, piece == .content { start = range.lowerBound }
                if start != nil { end = range.upperBound }
            }
        }
        if let first = start { ranges.append(first..<end) }
        return ranges
    }

    /// The statement to run for a cursor at `position`: the one around it, else the last one
    /// before it (the cursor just after a `;`), else the first.
    public static func statement(at position: String.Index, in sql: String) -> Range<String.Index>? {
        let all = statements(in: sql)
        if let around = all.first(where: { $0.lowerBound <= position && position <= $0.upperBound }) { return around }
        return all.last { $0.upperBound < position } ?? all.first
    }

    /// The first keyword, uppercased, after any comments: `SELECT`, `PRAGMA`, `WITH`.
    public static func firstKeyword(of sql: String) -> String? {
        var keyword: String?
        scan(sql) { piece, range in
            guard keyword == nil, piece == .content else { return }
            let word = sql[range.lowerBound...].prefix { $0.isLetter || $0 == "_" }
            keyword = word.isEmpty ? "" : word.uppercased()
        }
        return keyword?.isEmpty == false ? keyword : nil
    }

    /// `sql` with each comment replaced by a space.
    public static func removingComments(from sql: String) -> String {
        var result = ""
        scan(sql) { piece, range in
            result += piece == .comment ? " " : sql[range]
        }
        return result
    }

    private enum Piece: Equatable {
        case content, whitespace, comment, separator
    }

    /// Calls `body` with consecutive pieces of `sql` that together cover all of it. A string or
    /// quoted name is one content piece, so its semicolons and dashes are never seen.
    private static func scan(_ sql: String, _ body: (Piece, Range<String.Index>) -> Void) {
        let scalars = sql.unicodeScalars
        var index = scalars.startIndex
        func next(_ i: String.Index) -> String.Index { scalars.index(after: i) }
        func peek(_ i: String.Index) -> Unicode.Scalar? { i < scalars.endIndex ? scalars[i] : nil }
        /// Just past the closing `close`; a doubled `close` is an escaped one.
        func endOfQuoted(after open: String.Index, close: Unicode.Scalar, doubles: Bool) -> String.Index {
            var i = next(open)
            while i < scalars.endIndex {
                if scalars[i] == close {
                    let after = next(i)
                    if doubles, peek(after) == close {
                        i = next(after)
                        continue
                    }
                    return after
                }
                i = next(i)
            }
            return scalars.endIndex
        }
        while index < scalars.endIndex {
            let scalar = scalars[index]
            let after = next(index)
            let end: String.Index
            let piece: Piece
            switch scalar {
            case ";":
                (end, piece) = (after, .separator)
            case "-" where peek(after) == "-":
                var i = after
                while i < scalars.endIndex, scalars[i] != "\n" { i = next(i) }
                (end, piece) = (i, .comment)
            case "/" where peek(after) == "*":
                var i = next(after)
                while i < scalars.endIndex, !(scalars[i] == "*" && peek(next(i)) == "/") { i = next(i) }
                (end, piece) = (i < scalars.endIndex ? next(next(i)) : i, .comment)
            case "'":
                (end, piece) = (endOfQuoted(after: index, close: "'", doubles: true), .content)
            case "\"", "`":
                (end, piece) = (endOfQuoted(after: index, close: scalar, doubles: true), .content)
            case "[":
                (end, piece) = (endOfQuoted(after: index, close: "]", doubles: false), .content)
            default:
                if scalar.properties.isWhitespace {
                    var i = after
                    while i < scalars.endIndex, scalars[i].properties.isWhitespace { i = next(i) }
                    (end, piece) = (i, .whitespace)
                } else {
                    // A run of anything else, up to the next character that starts a piece.
                    var i = after
                    while let s = peek(i), !s.properties.isWhitespace, !";'\"`[".unicodeScalars.contains(s),
                        !(s == "-" && peek(next(i)) == "-"), !(s == "/" && peek(next(i)) == "*")
                    {
                        i = next(i)
                    }
                    (end, piece) = (i, .content)
                }
            }
            body(piece, index..<end)
            index = end
        }
    }
}
