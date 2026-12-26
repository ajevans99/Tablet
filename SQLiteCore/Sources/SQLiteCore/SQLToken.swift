/// A piece of SQL text: a word, a literal, a symbol, a comment, or the space between them.
///
/// The tokens of a string cover all of it. Text SQLite wouldn't accept still becomes tokens, so
/// that SQL can be colored, completed and formatted while it's being written.
public struct SQLToken: Sendable, Hashable {
    public enum Kind: Sendable {
        /// A word on SQLite's keyword list. Many of them can also be names, such as `key`.
        case keyword
        case name, quotedName, string, number, parameter, symbol, comment, whitespace
    }

    public var kind: Kind
    public var text: Substring
    /// Whether a quoted token or a `/* */` comment has its end.
    public var isTerminated = true

    public static func tokens(in sql: String) -> [SQLToken] {
        var tokens: [SQLToken] = []
        let scalars = sql.unicodeScalars
        var index = scalars.startIndex
        func peek(_ i: String.Index, _ offset: Int = 0) -> Unicode.Scalar? {
            scalars.index(i, offsetBy: offset, limitedBy: scalars.endIndex).flatMap { $0 < scalars.endIndex ? scalars[$0] : nil }
        }
        func end(from i: String.Index, while matches: (Unicode.Scalar) -> Bool) -> String.Index {
            scalars[i...].firstIndex { !matches($0) } ?? scalars.endIndex
        }
        func emit(_ kind: Kind, to end: String.Index, isTerminated: Bool = true) {
            tokens.append(SQLToken(kind: kind, text: sql[index..<end], isTerminated: isTerminated))
            index = end
        }
        /// Ends at the closing `close`; a doubled one is an escape, except for `]`.
        func emitQuoted(_ kind: Kind, from open: String.Index, close: Unicode.Scalar) {
            var i = scalars.index(after: open)
            while let next = scalars[i...].firstIndex(of: close) {
                i = scalars.index(after: next)
                guard close != "]", peek(i) == close else { return emit(kind, to: i) }
                i = scalars.index(after: i)
            }
            emit(kind, to: scalars.endIndex, isTerminated: false)
        }
        while index < scalars.endIndex {
            let scalar = scalars[index]
            let next = peek(index, 1)
            switch scalar {
            case _ where scalar.properties.isWhitespace:
                emit(.whitespace, to: end(from: index) { $0.properties.isWhitespace })
            case "-" where next == "-":
                emit(.comment, to: end(from: index) { $0 != "\n" && $0 != "\r" })
            case "/" where next == "*":
                let close = scalars[scalars.index(index, offsetBy: 2)...].firstRange(of: "*/".unicodeScalars)
                emit(.comment, to: close?.upperBound ?? scalars.endIndex, isTerminated: close != nil)
            case "'": emitQuoted(.string, from: index, close: "'")
            case "\"", "`": emitQuoted(.quotedName, from: index, close: scalar)
            case "[": emitQuoted(.quotedName, from: index, close: "]")
            case "x" where next == "'", "X" where next == "'":
                emitQuoted(.string, from: scalars.index(after: index), close: "'")
            case "0"..."9",
                "." where next.map(isDigit) == true:
                emit(.number, to: endOfNumber(from: index))
            case "?", ":", "@", "$":
                let end = end(from: scalars.index(after: index), while: isNameScalar)
                emit(scalar == "?" || end > scalars.index(after: index) ? .parameter : .symbol, to: end)
            case _ where isNameScalar(scalar):
                let end = end(from: index, while: isNameScalar)
                emit(keywords.contains(sql[index..<end].uppercased()) ? .keyword : .name, to: end)
            default:
                let length = operators.first { sql[index...].unicodeScalars.starts(with: $0.unicodeScalars) }?.count ?? 1
                emit(.symbol, to: scalars.index(index, offsetBy: length))
            }
        }
        return tokens

        /// `1`, `.5`, `1e-9`, `0x1F`, `1_000`. Letters straight after a number are part of it, since
        /// they can't start a word there.
        func endOfNumber(from start: String.Index) -> String.Index {
            let isHex = scalars[start] == "0" && (peek(start, 1) == "x" || peek(start, 1) == "X")
            var i = start
            while let scalar = peek(i) {
                if isNameScalar(scalar) || scalar == "." {
                    i = scalars.index(after: i)
                    if !isHex, scalar == "e" || scalar == "E", peek(i) == "-" || peek(i) == "+", peek(i, 1).map(isDigit) == true {
                        i = scalars.index(after: i)
                    }
                } else {
                    break
                }
            }
            return i
        }
    }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool { ("0"..."9").contains(scalar) }

    /// Whether SQLite takes `scalar` as part of a bare name, as it does everything outside ASCII.
    static func isNameScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9", "_", "$": true
        default: scalar.value > 127 && !scalar.properties.isWhitespace
        }
    }

    /// Longest first.
    private static let operators = ["->>", "->", "||", "<=", ">=", "<>", "!=", "==", "<<", ">>"]

    /// SQLite's keywords (https://sqlite.org/lang_keywords.html).
    public static let keywords: Set<String> = [
        "ABORT", "ACTION", "ADD", "AFTER", "ALL", "ALTER", "ALWAYS", "ANALYZE", "AND", "AS", "ASC", "ATTACH",
        "AUTOINCREMENT", "BEFORE", "BEGIN", "BETWEEN", "BY", "CASCADE", "CASE", "CAST", "CHECK", "COLLATE",
        "COLUMN", "COMMIT", "CONFLICT", "CONSTRAINT", "CREATE", "CROSS", "CURRENT", "CURRENT_DATE",
        "CURRENT_TIME", "CURRENT_TIMESTAMP", "DATABASE", "DEFAULT", "DEFERRABLE", "DEFERRED", "DELETE", "DESC",
        "DETACH", "DISTINCT", "DO", "DROP", "EACH", "ELSE", "END", "ESCAPE", "EXCEPT", "EXCLUDE", "EXCLUSIVE",
        "EXISTS", "EXPLAIN", "FAIL", "FILTER", "FIRST", "FOLLOWING", "FOR", "FOREIGN", "FROM", "FULL",
        "GENERATED", "GLOB", "GROUP", "GROUPS", "HAVING", "IF", "IGNORE", "IMMEDIATE", "IN", "INDEX", "INDEXED",
        "INITIALLY", "INNER", "INSERT", "INSTEAD", "INTERSECT", "INTO", "IS", "ISNULL", "JOIN", "KEY", "LAST",
        "LEFT", "LIKE", "LIMIT", "MATCH", "MATERIALIZED", "NATURAL", "NO", "NOT", "NOTHING", "NOTNULL", "NULL",
        "NULLS", "OF", "OFFSET", "ON", "OR", "ORDER", "OTHERS", "OUTER", "OVER", "PARTITION", "PLAN", "PRAGMA",
        "PRECEDING", "PRIMARY", "QUERY", "RAISE", "RANGE", "RECURSIVE", "REFERENCES", "REGEXP", "REINDEX",
        "RELEASE", "RENAME", "REPLACE", "RESTRICT", "RETURNING", "RIGHT", "ROLLBACK", "ROW", "ROWS", "SAVEPOINT",
        "SELECT", "SET", "TABLE", "TEMP", "TEMPORARY", "THEN", "TIES", "TO", "TRANSACTION", "TRIGGER", "UNBOUNDED",
        "UNION", "UNIQUE", "UPDATE", "USING", "VACUUM", "VALUES", "VIEW", "VIRTUAL", "WHEN", "WHERE", "WINDOW",
        "WITH", "WITHOUT", "STRICT", "STORED",
    ]
}

/// A token that isn't space or a comment, in the statement it's part of.
struct SQLWord {
    var token: SQLToken
    /// The text in capitals, if it's used as a keyword here: `KEY` in `PRIMARY KEY`, but `nil` for a
    /// column named `key`.
    var keyword: String?
    /// The word's comments: those on lines of their own before it, and those after it on its line.
    var before: [SQLToken] = []
    var after: [SQLToken] = []

    var text: Substring { token.text }

    func isSymbol(_ symbol: String) -> Bool { token.kind == .symbol && token.text == symbol }

    /// The name this is, without quotes.
    var name: String? {
        guard keyword == nil else { return nil }
        switch token.kind {
        case .name, .keyword: return String(text)
        case .quotedName:
            let inner = text.dropFirst().dropLast(token.isTerminated ? 1 : 0)
            guard let quote = text.first, quote != "[" else { return String(inner) }
            return String(inner).replacing("\(quote)\(quote)", with: "\(quote)")
        default: return nil
        }
    }
}

extension [SQLWord] {
    /// Works out which words are keywords where they are. SQLite lets many of them be names, so
    /// `ORDER BY desc DESC` is sorted by a column named `desc`.
    mutating func resolveKeywords() {
        var openCases = 0
        for index in indices {
            self[index].keyword = nil
            guard self[index].token.kind == .keyword else { continue }
            let word = self[index].text.uppercased()
            guard isKeyword(word, at: index, isInCase: openCases > 0) else { continue }
            self[index].keyword = word
            if word == "CASE" { openCases += 1 }
            if word == "END" { openCases -= 1 }
        }
    }

    /// The keyword at `index`, or `nil` for a name or the end.
    func keyword(at index: Int) -> String? { indices.contains(index) ? self[index].keyword : nil }

    /// Whether the word before `index` ends an operand, so an operator or a new clause comes next.
    func followsOperand(_ index: Int) -> Bool { index > 0 && endsOperand(index - 1) }

    func endsOperand(_ index: Int) -> Bool {
        let word = self[index]
        if let keyword = word.keyword { return Self.operandKeywords.contains(keyword) }
        switch word.token.kind {
        case .name, .quotedName, .keyword, .string, .number, .parameter: return true
        case .symbol: return word.text == ")" || (word.text == "*" && !followsOperand(index))
        case .comment, .whitespace: return false
        }
    }

    /// Whether the word at `index` is the `FROM` of `IS DISTINCT FROM`.
    func isDistinctFrom(_ index: Int) -> Bool {
        keyword(at: index) == "FROM" && keyword(at: index - 1) == "DISTINCT" && ["IS", "NOT"].contains(keyword(at: index - 2))
    }

    private func isKeyword(_ word: String, at index: Int, isInCase: Bool) -> Bool {
        func upper(_ offset: Int) -> String? {
            indices.contains(index + offset) ? self[index + offset].text.uppercased() : nil
        }
        let next = upper(1)
        let previous = keyword(at: index - 1)
        if next == "." || upper(-1) == "." { return false }
        if previous == "AS" { return next == "(" && word == "MATERIALIZED" || word == "NOT" }
        if Self.reserved.contains(word) { return true }
        let followsOperand = followsOperand(index)
        switch word {
        case "BY": return ["GROUP", "ORDER", "PARTITION"].contains(previous)
        case "ASC", "DESC", "OFFSET": return followsOperand
        case "LIKE", "GLOB", "REGEXP", "MATCH": return followsOperand || previous == "NOT"
        case "LEFT", "RIGHT", "FULL", "INNER", "CROSS", "NATURAL", "OUTER":
            var offset = 1
            while let word = upper(offset), Self.joinWords.contains(word) { offset += 1 }
            return upper(offset) == "JOIN" || (upper(offset) == nil && (followsOperand || previous.map(Self.joinWords.contains) == true))
        case "CAST": return next == "("
        case "END": return isInCase
        case "EXPLAIN": return index == 0
        case "QUERY": return previous == "EXPLAIN"
        case "PLAN": return previous == "QUERY"
        case "WITH": return index == 0 || upper(-1) == "(" || previous == "EXPLAIN" || previous == "PLAN"
        case "RECURSIVE": return previous == "WITH"
        case "MATERIALIZED": return previous == "NOT"
        case "NULLS": return next == "FIRST" || next == "LAST"
        case "FIRST", "LAST": return previous == "NULLS"
        case "OVER": return upper(-1) == ")"
        case "FILTER": return upper(-1) == ")" && next == "("
        case "WINDOW": return followsOperand && upper(2) == "AS"
        case "PARTITION": return next == "BY" || next == nil
        case "ROWS", "RANGE", "GROUPS":
            return next == "BETWEEN" || next == "UNBOUNDED" || next == "CURRENT" || upper(2) == "PRECEDING"
        case "UNBOUNDED": return next == "PRECEDING" || next == "FOLLOWING"
        case "PRECEDING", "FOLLOWING": return previous == "UNBOUNDED" || followsOperand
        case "CURRENT": return next == "ROW"
        case "ROW": return previous == "CURRENT"
        case "EXCLUDE": return next == "NO" || next == "CURRENT" || next == "GROUP" || next == "TIES"
        case "NO", "TIES": return previous == "EXCLUDE"
        case "OTHERS": return previous == "NO"
        case "CURRENT_DATE", "CURRENT_TIME", "CURRENT_TIMESTAMP": return true
        default: return false
        }
    }

    static let joinWords: Set<String> = ["LEFT", "RIGHT", "FULL", "INNER", "CROSS", "NATURAL", "OUTER"]

    private static let operandKeywords: Set<String> = [
        "NULL", "END", "ISNULL", "NOTNULL", "CURRENT_DATE", "CURRENT_TIME", "CURRENT_TIMESTAMP", "ASC", "DESC", "FIRST", "LAST",
    ]

    /// Those that a query uses and that SQLite never takes as a name.
    private static let reserved: Set<String> = [
        "ALL", "AND", "AS", "BETWEEN", "CASE", "COLLATE", "DISTINCT", "ELSE", "ESCAPE", "EXCEPT", "EXISTS", "FROM", "GROUP",
        "HAVING", "IN", "INTERSECT", "IS", "ISNULL", "JOIN", "LIMIT", "NOT", "NOTNULL", "NULL", "ON", "OR", "ORDER", "SELECT",
        "THEN", "UNION", "USING", "VALUES", "WHEN", "WHERE",
    ]
}
