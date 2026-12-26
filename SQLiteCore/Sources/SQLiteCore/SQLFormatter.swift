/// Lays out queries: each clause on a line, long ones split at their commas, `AND`s and `OR`s, and
/// keywords in capitals.
///
/// It changes only space and the case of keywords, and the same SQL always comes out the same,
/// however it was laid out before.
public enum SQLFormatter {
    /// How long a line can get before it's split. A line with nowhere to split it can be longer.
    static let width = 60
    /// Parentheses nested deeper than this leave a statement as it was.
    private static let maximumDepth = 100

    /// Formats each statement in `sql`, with a blank line between them. Those that aren't queries,
    /// and those with unbalanced parentheses, stay as they are.
    public static func format(_ sql: String) -> String {
        let tokens = SQLToken.tokens(in: sql)
        guard tokens.allSatisfy(\.isTerminated) else { return sql }
        let script = Script(tokens, in: sql)
        var parts = script.statements.map { statement -> String in
            guard var layout = Layout(statement.words) else { return String(sql[statement.range]) }
            return layout.format()
        }
        if !script.comments.isEmpty { parts.append(script.comments.map { String($0.text) }.joined(separator: "\n")) }
        return parts.joined(separator: "\n\n")
    }

    /// Where a cursor at `offset` in `original` belongs in `formatted`, both in UTF-16 units: after
    /// the same character.
    public static func cursor(_ offset: Int, in original: String, formattedAs formatted: String) -> Int {
        func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || (0x09...0x0D).contains(unit) }
        var remaining = original.utf16.prefix(offset).count { !isSpace($0) }
        guard remaining > 0 else { return 0 }
        for (position, unit) in formatted.utf16.enumerated() where !isSpace(unit) {
            remaining -= 1
            if remaining == 0 { return position + 1 }
        }
        return formatted.utf16.count
    }

    // MARK: Statements

    private struct Script {
        struct Statement {
            var words: [SQLWord]
            var range: Range<String.Index>
        }

        var statements: [Statement] = []
        /// Those after the last statement.
        var comments: [SQLToken] = []

        init(_ tokens: [SQLToken], in sql: String) {
            var words: [SQLWord] = []
            var start: String.Index?
            /// Whether the next comment is on the same line as the last word.
            var isOnLine = false
            func finish(at end: String.Index) {
                // A lone `;` is nothing to keep.
                if let start, words.contains(where: { !$0.isSymbol(";") }) {
                    statements.append(Statement(words: words, range: start..<end))
                }
                words = []
                start = nil
            }
            for token in tokens {
                switch token.kind {
                case .whitespace:
                    if token.text.contains(where: \.isNewline) { isOnLine = false }
                case .comment:
                    if isOnLine, !words.isEmpty {
                        words[words.count - 1].after.append(token)
                    } else {
                        if words.last?.isSymbol(";") == true { finish(at: words[words.count - 1].endIndex) }
                        if start == nil { start = token.text.startIndex }
                        comments.append(token)
                    }
                default:
                    if words.last?.isSymbol(";") == true { finish(at: words[words.count - 1].endIndex) }
                    if start == nil { start = token.text.startIndex }
                    words.append(SQLWord(token: token, before: comments))
                    comments = []
                    isOnLine = true
                }
            }
            if let last = words.last { finish(at: last.endIndex) }
        }
    }

    // MARK: Layout

    /// Writes one statement. Its words are laid out by range: `partners` has the other end of each
    /// parenthesis and `CASE`.
    private struct Layout {
        private var words: [SQLWord]
        private var partners: [Int: Int] = [:]
        private var writer = Writer()

        /// `nil` when the statement isn't a query to lay out.
        init?(_ words: [SQLWord]) {
            self.words = words
            self.words.resolveKeywords()
            moveCommentsPastCommas()
            guard ["SELECT", "WITH", "VALUES", "EXPLAIN"].contains(self.words[0].keyword) else { return nil }
            var open: [Int] = []
            for (index, word) in self.words.enumerated() {
                if word.isSymbol("(") || word.keyword == "CASE" {
                    open.append(index)
                    guard open.count <= maximumDepth else { return nil }
                } else if word.isSymbol(")") || word.keyword == "END" {
                    guard let start = open.popLast(), self.words[start].isSymbol("(") == word.isSymbol(")") else { return nil }
                    partners[start] = index
                }
            }
            guard open.isEmpty else { return nil }
        }

        mutating func format() -> String {
            let hasEnd = words.last?.isSymbol(";") == true
            writeQuery(0..<words.count - (hasEnd ? 1 : 0), indent: 0)
            if hasEnd { writer.write(words[words.count - 1], indent: 0) }
            return writer.text
        }

        /// Moves comments between a word and its comma to after the comma, where the line ends.
        private mutating func moveCommentsPastCommas() {
            for index in words.indices.dropFirst() where words[index].isSymbol(",") {
                words[index].after.insert(contentsOf: words[index - 1].after, at: 0)
                words[index - 1].after = []
                guard index + 1 < words.count else { continue }
                // Only one comment that ends the line fits on it.
                let end = words[index].after.firstIndex(where: \.endsLine).map { $0 + 1 } ?? words[index].after.count
                let moved = words[index].before + words[index].after[end...]
                words[index].after.removeSubrange(end...)
                words[index].before = []
                words[index + 1].before.insert(contentsOf: moved, at: 0)
            }
        }

        /// The first word of each piece of `range`, taking parentheses and `CASE` as one piece.
        private func pieces(_ range: Range<Int>) -> [Int] {
            var result: [Int] = []
            var index = range.lowerBound
            while index < range.upperBound {
                result.append(index)
                index = (partners[index] ?? index) + 1
            }
            return result
        }

        private func split(_ range: Range<Int>, before starts: [Int]) -> [Range<Int>] {
            let bounds = [range.lowerBound] + starts.filter { $0 > range.lowerBound } + [range.upperBound]
            return zip(bounds, bounds.dropFirst()).map { $0..<$1 }
        }

        /// The items of a list, each with the comma after it.
        private func items(_ range: Range<Int>) -> [Range<Int>] {
            split(range, before: pieces(range).filter { words[$0].isSymbol(",") && $0 + 1 < range.upperBound }.map { $0 + 1 })
        }

        /// The conditions that `AND` and `OR` join, each starting with its `AND` or `OR`.
        private func conditions(_ range: Range<Int>) -> [Range<Int>] {
            var isBetween = false
            return split(
                range,
                before: pieces(range).filter { index in
                    switch words[index].keyword {
                    case "BETWEEN": isBetween = true
                    case "AND" where isBetween: isBetween = false
                    case "AND", "OR", "ON", "USING": return true
                    default: break
                    }
                    return false
                })
        }

        // MARK: Clauses

        private mutating func writeQuery(_ range: Range<Int>, indent: Int) {
            for clause in split(range, before: pieces(range).filter(startsClause)) {
                if clause.lowerBound > range.lowerBound { writer.newline(indent) }
                writeClause(clause, indent: indent)
            }
        }

        private func startsClause(_ index: Int) -> Bool {
            guard let keyword = words[index].keyword else { return false }
            let previous = words.keyword(at: index - 1)
            switch keyword {
            case "FROM": return !words.isDistinctFrom(index)
            case "JOIN": return previous.map([SQLWord].joinWords.contains) != true
            case _ where [SQLWord].joinWords.contains(keyword): return previous.map([SQLWord].joinWords.contains) != true
            // The keywords after a clause's first, and those that end a window's frame.
            case "GROUP": return previous != "EXCLUDE"
            default: return Self.clauses.contains(keyword)
            }
        }

        private static let clauses: Set<String> = [
            "WITH", "SELECT", "VALUES", "WHERE", "GROUP", "HAVING", "WINDOW", "ORDER", "LIMIT", "UNION", "INTERSECT", "EXCEPT",
            "PARTITION", "ROWS", "RANGE", "GROUPS",
        ]

        private mutating func writeClause(_ range: Range<Int>, indent: Int) {
            guard !writeOnLine(range, indent: indent) else { return }
            var body = range.lowerBound
            while body < range.upperBound, let keyword = words[body].keyword,
                body == range.lowerBound || ["BY", "DISTINCT", "ALL", "RECURSIVE", "JOIN"].contains(keyword)
                    || [SQLWord].joinWords.contains(keyword)
            {
                writer.write(words[body], indent: indent + 2)
                body += 1
            }
            let rest = body..<range.upperBound
            switch words[range.lowerBound].keyword {
            case "SELECT", "VALUES", "FROM", "GROUP", "ORDER", "PARTITION", "WINDOW":
                let items = items(rest)
                for item in items {
                    if items.count > 1 { writer.newline(indent + 2) }
                    writePiece(item, indent: items.count > 1 ? indent + 2 : indent)
                }
            case "WITH":
                for item in items(rest) {
                    if item.lowerBound > rest.lowerBound { writer.newline(indent) }
                    writePiece(item, indent: indent)
                }
            default:
                writeConditions(rest, indent: indent)
            }
        }

        /// Writes the first condition where the line is, and the others on lines of their own.
        private mutating func writeConditions(_ range: Range<Int>, indent: Int) {
            guard !range.isEmpty else { return }
            for condition in conditions(range) {
                let keyword = words[condition.lowerBound].keyword
                let joinsLine = (keyword == "ON" || keyword == "USING") && fits(condition)
                let isFirst = condition.lowerBound == range.lowerBound
                if !isFirst, !joinsLine { writer.newline(indent + 2) }
                writePiece(condition, indent: isFirst || joinsLine ? indent : indent + 2)
            }
        }

        // MARK: Expressions

        /// Writes part of an expression, breaking inside its parentheses and `CASE`s if it's long.
        private mutating func writePiece(_ range: Range<Int>, indent: Int) {
            guard !writeOnLine(range, indent: indent) else { return }
            for index in pieces(range) {
                guard let end = partners[index] else {
                    writer.write(words[index], indent: indent + 2)
                    continue
                }
                guard !writeOnLine(index..<end + 1, indent: indent) else { continue }
                let body = index + 1..<end
                writer.write(words[index], indent: indent + 2)
                if words[index].keyword == "CASE" {
                    let starts = pieces(body).filter { ["WHEN", "ELSE"].contains(words[$0].keyword) }
                    for branch in split(body, before: starts) where !branch.isEmpty {
                        if starts.contains(branch.lowerBound) { writer.newline(indent + 2) }
                        writePiece(branch, indent: indent + 2)
                    }
                    writer.newline(indent)
                } else {
                    writeParenthesized(body, indent: indent)
                }
                writer.write(words[end], indent: indent)
            }
        }

        private mutating func writeParenthesized(_ body: Range<Int>, indent: Int) {
            guard !body.isEmpty else { return }
            let isQuery = startsClause(body.lowerBound)
            let lines = [items(body), conditions(body)].first { $0.count > 1 }
            if isQuery {
                writer.newline(indent + 2)
                writeQuery(body, indent: indent + 2)
            } else if let lines {
                for line in lines {
                    writer.newline(indent + 2)
                    writePiece(line, indent: indent + 2)
                }
            } else {
                return writePiece(body, indent: indent)
            }
            writer.newline(indent)
        }

        // MARK: Lines

        private mutating func writeOnLine(_ range: Range<Int>, indent: Int) -> Bool {
            guard fits(range) else { return false }
            for index in range { writer.write(words[index], indent: indent + 2) }
            return true
        }

        /// Whether `range` fits in what's left of the line. A comment that ends a line can only be
        /// at its end, and one on a line of its own only at its start.
        private func fits(_ range: Range<Int>) -> Bool {
            guard !range.isEmpty else { return true }
            var line = writer.withoutText
            for index in range {
                var word = words[index]
                if index > range.lowerBound, !word.before.isEmpty { return false }
                word.before = []
                if index == range.upperBound - 1 {
                    word.after = []
                } else if word.after.contains(where: \.endsLine) {
                    return false
                }
                line.write(word, indent: 0)
                if line.column > width { return false }
            }
            return true
        }
    }

    // MARK: Writer

    private struct Writer {
        private(set) var text = ""
        private(set) var column = 0
        private var isAtLineStart = true
        /// Set after a comment that the rest of the line would become part of.
        private var needsNewline = false
        private var previous: SQLWord?
        /// Whether `previous` is a sign, as in `-1`, rather than an operator.
        private var previousIsSign = false
        private var previousEndsOperand = false

        /// For measuring what comes next.
        var withoutText: Writer {
            var writer = self
            writer.text = ""
            return writer
        }

        mutating func newline(_ indent: Int) {
            if isAtLineStart {
                text.removeLast(column)
            } else {
                text += "\n"
            }
            text += String(repeating: " ", count: indent)
            column = indent
            isAtLineStart = true
            needsNewline = false
        }

        /// Writes a word with its comments, continuing at `indent` if one of them ends the line.
        mutating func write(_ word: SQLWord, indent: Int) {
            let indent = isAtLineStart ? column : indent
            for comment in word.before {
                if !isAtLineStart { newline(indent) }
                append(comment.text)
                needsNewline = true
            }
            if needsNewline {
                newline(indent)
            } else if !isAtLineStart, needsSpace(before: word) {
                append(" ")
            }
            append(word.keyword ?? String(word.text))
            note(word)
            for comment in word.after {
                if needsNewline { newline(indent) } else { append(" ") }
                append(comment.text)
                if comment.endsLine { needsNewline = true }
            }
        }

        private mutating func append(_ string: some StringProtocol) {
            text += string
            if let newline = string.lastIndex(where: \.isNewline) {
                column = string[string.index(after: newline)...].count
            } else {
                column += string.count
            }
            isAtLineStart = false
        }

        private mutating func note(_ word: SQLWord) {
            let isSign = word.token.kind == .symbol && ["-", "+", "~"].contains(word.text) && !previousEndsOperand
            previousEndsOperand = [previous, word].compactMap(\.self).endsLastOperand
            previousIsSign = isSign
            previous = word
        }

        private func needsSpace(before word: SQLWord) -> Bool {
            guard let previous else { return false }
            if word.token.kind == .symbol {
                switch word.text {
                case ",", ")", ".", ";": return false
                case "(":
                    if previous.isSymbol("(") || previousIsSign { return false }
                    return previous.keyword.map { $0 != "CAST" } ?? (previous.name == nil)
                default: break
                }
            }
            if previous.isSymbol("(") || previous.isSymbol(".") { return false }
            // `- -1`, not `--1`, which is a comment.
            return !previousIsSign || word.text.first == previous.text.first
        }
    }
}

extension [SQLWord] {
    fileprivate var endsLastOperand: Bool { isEmpty ? false : endsOperand(count - 1) }
}

extension SQLWord {
    /// Past its last comment.
    fileprivate var endIndex: String.Index { after.last?.text.endIndex ?? text.endIndex }
}

extension SQLToken {
    /// Whether nothing can follow this comment on its line.
    fileprivate var endsLine: Bool { text.hasPrefix("--") || text.contains(where: \.isNewline) }
}
