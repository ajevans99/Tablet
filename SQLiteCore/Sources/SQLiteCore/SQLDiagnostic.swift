import GRDB
import SQLite3

/// Something SQLite won't accept in SQL that someone wrote, in words that say what to do about it.
public struct SQLDiagnostic: Sendable, Hashable {
    /// A change that corrects it.
    public struct Fix: Sendable, Hashable {
        /// What the change does, for a button, such as `Add Semicolon`.
        public var title: String
        /// What to replace, in UTF-16 units.
        public var range: Range<Int>
        public var text: String
    }

    /// Where it is in the SQL, in UTF-16 units. Never empty.
    public var range: Range<Int>
    public var message: String
    public var fix: Fix?
    /// Whether more SQL after it could make it right, as while it's being typed: the statement ends
    /// too soon, or doesn't read the table that a column is in.
    public var isUnfinished = false
}

extension SQLiteDatabase {
    /// Longer SQL isn't checked, so that a huge script doesn't take over the connection.
    private static let diagnosticLimit = (length: 200_000, statements: 200)

    /// Has SQLite compile each statement in `sql`, without running any, and explains what it won't
    /// accept: at most one problem for each statement, since SQLite stops at the first.
    ///
    /// `catalog` has the names to suggest for ones that are misspelled.
    public func diagnose(_ sql: String, catalog: SQLCompletionCatalog) async throws -> [SQLDiagnostic] {
        var sql = sql
        sql.makeContiguousUTF8()
        guard sql.utf8.count <= Self.diagnosticLimit.length else { return [] }
        let statements = SQLScript.statements(in: sql).prefix(Self.diagnosticLimit.statements)
        let script = sql
        return try await read { db in
            try statements.compactMap { range in
                try Task.checkCancellation()
                // SQLite runs some pragmas while it compiles them.
                guard SQLScript.firstKeyword(of: String(script[range])) != "PRAGMA" else { return nil }
                guard let error = SQLCompileError(compiling: String(script[range]), db) else { return nil }
                return SQLDiagnoser(sql: script, statement: range, catalog: catalog, compile: { SQLCompileError(compiling: $0, db) })
                    .diagnostic(for: error)
            }
        }
    }
}

/// Why SQLite couldn't compile a statement.
struct SQLCompileError {
    var message: String
    /// Where in the statement, in bytes of UTF-8, if SQLite says.
    var offset: Int?

    /// `nil` when it compiles, or fails for a reason that isn't in the SQL.
    init?(compiling sql: String, _ db: Database) {
        guard let connection = db.sqliteConnection else { return nil }
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(connection, sql, -1, &statement, nil)
        sqlite3_finalize(statement)
        guard code & 0xFF == SQLITE_ERROR else { return nil }
        message = String(cString: sqlite3_errmsg(connection))
        let offset = sqlite3_error_offset(connection)
        self.offset = offset < 0 ? nil : Int(offset)
    }
}

/// Turns SQLite's message about one statement into a ``SQLDiagnostic``.
struct SQLDiagnoser {
    private let sql: String
    private let statement: Range<String.Index>
    private let catalog: SQLCompletionCatalog
    private let compile: (String) -> SQLCompileError?
    private let words: [SQLWord]

    init(sql: String, statement: Range<String.Index>, catalog: SQLCompletionCatalog, compile: @escaping (String) -> SQLCompileError?) {
        self.sql = sql
        self.statement = statement
        self.catalog = catalog
        self.compile = compile
        var words = SQLToken.tokens(in: sql)
            .filter { $0.kind != .whitespace && $0.kind != .comment && statement.contains($0.text.startIndex) }
            .map { SQLWord(token: $0) }
        words.resolveKeywords()
        self.words = words
    }

    func diagnostic(for error: SQLCompileError) -> SQLDiagnostic? {
        guard !words.isEmpty else { return nil }
        let index = error.offset.flatMap(word)
        func subject(after prefix: String) -> String? {
            error.message.hasPrefix(prefix) ? String(error.message.dropFirst(prefix.count)) : nil
        }
        if error.message == "incomplete input" { return unfinished() }
        if error.message.hasSuffix("syntax error"), let index { return syntaxError(at: index, offset: error.offset ?? 0) }
        if subject(after: "unrecognized token: ") != nil { return unreadable(at: index ?? words.count - 1) }
        if let name = subject(after: "no such column: ") { return missingColumn(name, near: index) }
        if let name = subject(after: "no such table: ") { return missingTable(name) }
        if let name = subject(after: "ambiguous column name: ") { return ambiguousColumn(name, near: index) }
        if let name = subject(after: "no such function: ") { return missingFunction(name) }
        if let name = subject(after: "wrong number of arguments to function ") {
            return diagnostic(at: find(name) ?? index ?? 0, "\(name) has too many or too few arguments.")
        }
        if let name = subject(after: "misuse of aggregate function ") ?? subject(after: "misuse of aggregate: ") {
            let index = index ?? find(name) ?? 0
            let isInWhere = words[..<index].last { ["WHERE", "HAVING", "SELECT"].contains($0.keyword) }?.keyword == "WHERE"
            return diagnostic(
                at: index, isInWhere ? "\(name) can’t be used in WHERE. Use HAVING, after GROUP BY." : "\(name) can’t be used here.")
        }
        return diagnostic(at: index ?? 0, error.message.prefix(1).uppercased() + error.message.dropFirst() + ".")
    }

    // MARK: Syntax

    private static let statementStarts: Set<String> = ["SELECT", "WITH", "VALUES", "EXPLAIN", "PRAGMA", "INSERT", "UPDATE", "DELETE", "CREATE", "DROP"]

    private func syntaxError(at index: Int, offset: Int) -> SQLDiagnostic {
        let word = words[index]
        let text = word.text.uppercased()
        guard index > 0 else {
            if let corrected = keyword(insteadOf: index, offset: offset) { return corrected }
            return diagnostic(at: index, "A statement can’t start with “\(word.text)”.")
        }
        let previous = words[index - 1]
        let depth = words[..<index].reduce(0) { $0 + ($1.isSymbol("(") ? 1 : $1.isSymbol(")") ? -1 : 0) }

        if depth == 0, Self.statementStarts.contains(text), words.endsOperand(index - 1) {
            return diagnostic(
                at: index, "The statement before this \(text) needs a semicolon at its end.",
                fix: .init(title: "Add Semicolon", range: position(previous.text.endIndex, 0), text: ";"))
        }
        if previous.isSymbol(","), word.keyword != nil || word.isSymbol(")") || word.isSymbol(",") {
            return diagnostic(
                at: index - 1, "There’s an extra comma before “\(word.text)”.",
                fix: .init(title: "Remove Comma", range: range(of: previous), text: ""))
        }
        if ["GROUP", "ORDER", "PARTITION"].contains(previous.text.uppercased()) {
            let name = previous.text.uppercased()
            return diagnostic(
                at: index - 1, "\(name) needs BY after it.", fix: .init(title: "Add BY", range: position(previous.text.endIndex, 0), text: " BY"))
        }
        if word.isSymbol(")"), depth == 0 {
            return diagnostic(
                at: index, "This ) doesn’t have a matching (.", fix: .init(title: "Remove )", range: range(of: word), text: ""))
        }
        // The word itself, or the one before: SQLite takes FORM in `SELECT id FORM books` as a name
        // for id, and only stops at books.
        if let corrected = keyword(insteadOf: index, offset: offset) ?? keyword(insteadOf: index - 1, offset: offset) { return corrected }
        if let clause = word.keyword, !words.endsOperand(index - 1) {
            return diagnostic(at: index, "Something’s missing between “\(previous.text)” and “\(clause)”.")
        }
        return diagnostic(at: index, "“\(word.text)” doesn’t fit here. Check what comes before it.")
    }

    private func unfinished() -> SQLDiagnostic {
        var open: [Int] = []
        for (index, word) in words.enumerated() {
            if word.isSymbol("(") { open.append(index) }
            if word.isSymbol(")") { _ = open.popLast() }
        }
        let last = words.count - 1
        var result: SQLDiagnostic
        if let paren = open.last, words.endsOperand(last) {
            result = diagnostic(
                at: paren, "This ( doesn’t have a matching ).",
                fix: .init(title: "Add )", range: position(words[last].text.endIndex, 0), text: ")"))
        } else {
            result = diagnostic(at: last, "The statement isn’t finished. Something has to follow “\(words[last].text)”.")
        }
        result.isUnfinished = true
        return result
    }

    /// Text SQLite can't split into words, most often a string without its end.
    private func unreadable(at index: Int) -> SQLDiagnostic {
        let word = words[index]
        guard !word.token.isTerminated, let quote = word.text.first else {
            return diagnostic(at: index, "SQLite can’t read “\(word.text)”.")
        }
        var result = diagnostic(at: index, "This \(quote == "'" ? "text" : "name") doesn’t have a closing \(quote == "[" ? "]" : String(quote)).")
        // Only its first line, or everything after it would be underlined.
        let line = word.text.prefix { !$0.isNewline }
        result.range = position(line.startIndex, line.utf16.count)
        return result
    }

    private static let commonKeywords = [
        "SELECT", "FROM", "WHERE", "GROUP", "ORDER", "HAVING", "LIMIT", "OFFSET", "JOIN", "LEFT", "INNER", "OUTER", "CROSS", "USING", "DISTINCT",
        "UNION", "BETWEEN", "LIKE", "WITH", "VALUES", "CASE", "WHEN", "THEN", "ELSE", "END", "AND", "NOT", "DESC", "ASC", "EXISTS", "EXPLAIN",
    ]

    /// A keyword that the word at `index` is nearly, if SQLite gets further with it.
    private func keyword(insteadOf index: Int, offset: Int) -> SQLDiagnostic? {
        let word = words[index]
        guard word.keyword == nil, word.token.kind == .name || word.token.kind == .keyword, word.text.count > 2 else { return nil }
        let text = word.text.uppercased()
        for keyword in Self.closest(to: text, in: Self.commonKeywords) where keyword != text {
            let corrected = sql[statement.lowerBound..<word.text.startIndex] + keyword + sql[word.text.endIndex..<statement.upperBound]
            if let error = compile(String(corrected)) {
                // Names can still be wrong once the grammar is right.
                let isFurther = !error.message.hasSuffix("syntax error") || (error.offset ?? 0) > offset + 1
                guard isFurther else { continue }
            }
            return diagnostic(
                at: index, "“\(word.text)” isn’t a keyword. Did you mean \(keyword)?",
                fix: .init(title: "Change to \(keyword)", range: range(of: word), text: keyword))
        }
        return nil
    }

    // MARK: Names

    private func missingColumn(_ name: String, near index: Int?) -> SQLDiagnostic {
        let column = Self.lastPart(of: name)
        let index = find(column, from: index ?? 0) ?? find(column) ?? index ?? 0
        let word = words[index]
        if let straight = Self.straightened(word.text) {
            return diagnostic(
                at: index, "SQLite needs straight quotation marks, not curly ones.",
                fix: .init(title: "Straighten Quotes", range: range(of: word), text: straight))
        }
        let sources = Array(SQLOutline(words, catalog: catalog).visibleSources(at: index).joined())
        let qualifier = index > 1 && words[index - 1].isSymbol(".") ? words[index - 2].name : nil
        let searched = qualifier.map { name in sources.filter { $0.name?.isSameSQLName(as: name) == true } } ?? sources
        if let qualifier, searched.isEmpty, catalog.table(named: qualifier) != nil {
            return diagnostic(at: index - 2, "This statement doesn’t read “\(qualifier)”. Add it with JOIN, or after FROM.", isUnfinished: true)
        }
        if let qualifier, searched.isEmpty {
            return diagnostic(at: index - 2, "Nothing in this statement is named “\(qualifier)”.", isUnfinished: true)
        }
        if let match = Self.closest(to: column, in: searched.flatMap(\.columns)).first {
            return diagnostic(
                at: index, "There’s no column named “\(column)”. Did you mean “\(match)”?",
                fix: .init(title: "Change to \(match)", range: range(of: word), text: SQLCompletionCatalog.identifier(match)))
        }
        // Text without quotation marks, as in `country = England`.
        let comparisons: Set<Substring> = ["=", "==", "!=", "<>", "<", ">", "<=", ">="]
        if qualifier == nil, index > 0, word.token.kind == .name, comparisons.contains(words[index - 1].text) || words[index - 1].keyword == "LIKE" {
            return diagnostic(
                at: index, "There’s no column named “\(column)”. If it’s text, put it in single quotation marks.",
                fix: .init(title: "Add Quotes", range: range(of: word), text: "'\(word.text)'"))
        }
        let holders = catalog.tables.filter { $0.columns.contains { $0.isSameSQLName(as: column) } }.map(\.name)
        if qualifier == nil, !sources.isEmpty, let holder = holders.first {
            let others = holders.count == 1 ? "" : ", and \(holders.count - 1 == 1 ? "another table" : "\(holders.count - 1) other tables")"
            return diagnostic(at: index, "“\(column)” is a column of “\(holder)”\(others), which this statement doesn’t read.", isUnfinished: true)
        }
        if sources.isEmpty {
            return diagnostic(at: index, "There’s no column named “\(column)”, because this statement has no FROM.", isUnfinished: true)
        }
        let place = searched.count == 1 ? searched[0].table.map { " in “\($0.name)”" } ?? "" : ""
        return diagnostic(
            at: index,
            "There’s no column named “\(column)”\(place).")
    }

    private func missingTable(_ name: String) -> SQLDiagnostic {
        let table = Self.lastPart(of: name)
        let index =
            words.indices.first { index in
                words[index].name?.isSameSQLName(as: table) == true && index > 0
                    && (["FROM", "JOIN"].contains(words[index - 1].keyword) || words[index - 1].isSymbol(",") || words[index - 1].isSymbol("."))
            } ?? find(table) ?? 0
        if let straight = Self.straightened(words[index].text) {
            return diagnostic(
                at: index, "SQLite needs straight quotation marks, not curly ones.",
                fix: .init(title: "Straighten Quotes", range: range(of: words[index]), text: straight))
        }
        guard let match = Self.closest(to: table, in: catalog.tables.map(\.name)).first else {
            return diagnostic(at: index, "There’s no table or view named “\(table)”.")
        }
        return diagnostic(
            at: index, "There’s no table named “\(table)”. Did you mean “\(match)”?",
            fix: .init(title: "Change to \(match)", range: range(of: words[index]), text: SQLCompletionCatalog.identifier(match)))
    }

    private func ambiguousColumn(_ name: String, near index: Int?) -> SQLDiagnostic {
        let column = Self.lastPart(of: name)
        let index = find(column, from: index ?? 0) ?? index ?? 0
        let holders = SQLOutline(words, catalog: catalog).visibleSources(at: index).joined()
            .filter { $0.columns.contains { $0.isSameSQLName(as: column) } }.compactMap(\.name)
        guard holders.count > 1 else { return diagnostic(at: index, "More than one table has a column named “\(column)”. Say which one you mean.") }
        let qualified = holders.map { SQLCompletionCatalog.identifier($0) + "." + words[index].text }
        return diagnostic(
            at: index, "“\(column)” could be \(qualified.prefix(3).joined(separator: " or ")). Say which one you mean.",
            fix: .init(title: "Use \(qualified[0])", range: range(of: words[index]), text: qualified[0]))
    }

    private func missingFunction(_ name: String) -> SQLDiagnostic {
        let index = find(name) ?? 0
        guard let match = Self.closest(to: name, in: SQLCompletionCatalog.functions).first else {
            return diagnostic(at: index, "SQLite doesn’t have a function named “\(name)”.")
        }
        return diagnostic(
            at: index, "There’s no function named “\(name)”. Did you mean “\(match)”?",
            fix: .init(title: "Change to \(match)", range: range(of: words[index]), text: match))
    }

    // MARK: Places

    /// The word at `offset` bytes into the statement, or the next one.
    private func word(at offset: Int) -> Int? {
        guard let place = sql.utf8.index(statement.lowerBound, offsetBy: offset, limitedBy: statement.upperBound) else { return nil }
        return words.firstIndex { $0.text.endIndex > place } ?? words.indices.last
    }

    /// The word that has a name, which may be written `count()` in a message.
    private func find(_ name: String, from start: Int = 0) -> Int? {
        let name = name.hasSuffix("()") ? String(name.dropLast(2)) : name
        return words.indices.first { $0 >= start && (words[$0].name ?? String(words[$0].text)).isSameSQLName(as: name) }
    }

    private func position(_ index: String.Index, _ length: Int) -> Range<Int> {
        let start = sql.utf16.distance(from: sql.startIndex, to: index)
        return start..<start + length
    }

    private func range(of word: SQLWord) -> Range<Int> { position(word.text.startIndex, word.text.utf16.count) }

    private func diagnostic(at index: Int, _ message: String, fix: SQLDiagnostic.Fix? = nil, isUnfinished: Bool = false) -> SQLDiagnostic {
        SQLDiagnostic(range: range(of: words[index]), message: message, fix: fix, isUnfinished: isUnfinished)
    }

    // MARK: Text

    private static func lastPart(of name: String) -> String { name.split(separator: ".").last.map(String.init) ?? name }

    /// `text` with straight quotation marks, if it has curly ones.
    private static func straightened(_ text: Substring) -> String? {
        let result = String(text.map { "“”".contains($0) ? "\"" : "‘’".contains($0) ? "'" : $0 })
        return result == text ? nil : result
    }

    /// Those of `candidates` that `text` is most likely a misspelling of, the likeliest first.
    static func closest(to text: String, in candidates: [String]) -> [String] {
        let limit = text.count < 3 ? 0 : text.count < 6 ? 1 : 2
        var seen = Set<String>()
        return candidates.compactMap { candidate -> (String, Int)? in
            guard abs(candidate.count - text.count) <= limit, seen.insert(candidate).inserted else { return nil }
            let distance = distance(text.lowercased(), candidate.lowercased())
            return distance > 0 && distance <= limit ? (candidate, distance) : nil
        }.enumerated().sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.map(\.element.0)
    }

    /// How many letters to add, drop, change or swap with the next to turn `a` into `b`.
    private static func distance(_ a: String, _ b: String) -> Int {
        let (a, b) = (Array(a), Array(b))
        var rows = [Array(0...b.count)]
        for i in 1...max(a.count, 1) where i <= a.count {
            var row = [i]
            for j in 1...max(b.count, 1) where j <= b.count {
                var best = min(rows[i - 1][j] + 1, row[j - 1] + 1, rows[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { best = min(best, rows[i - 2][j - 2] + 1) }
                row.append(best)
            }
            rows.append(row)
        }
        return rows[a.count][b.count]
    }
}
