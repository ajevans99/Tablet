/// Something the SQL editor can put at the cursor.
public struct SQLCompletion: Sendable, Hashable {
    public enum Kind: Sendable {
        case column, table, source, function, keyword, join, symbol
    }

    public var kind: Kind
    /// What to show, such as `title` or `JOIN authors ON authors.id = books.author_id`.
    public var label: String
    /// What to put in place of ``replacing``. It ends with a space if something else can follow, and
    /// what's there already doesn't make that wrong, as a comma or another space would.
    public var text: String
    /// The part of the SQL to replace, in UTF-16 units: what's typed of the word at the cursor.
    public var replacing: Range<Int>
}

/// The names in a database that SQL can use, and what of them fits where the cursor is.
///
/// It reads the statement around the cursor with a scanner rather than a parser, since a statement
/// that's being written rarely parses.
public struct SQLCompletionCatalog: Sendable {
    public struct Table: Sendable, Hashable {
        public var name: String
        public var columns: [String]
        public var primaryKey: [String]
        public var foreignKeys: [ForeignKeyInfo]
    }

    public private(set) var tables: [Table] = []
    private var indexes: [String: Int] = [:]

    /// A catalog of tables whose columns aren't known yet.
    public init(tables names: [String] = []) {
        self.init(names.map { Table(name: $0, columns: [], primaryKey: [], foreignKeys: []) })
    }

    public init(names: [String], describing descriptions: [TableDescription]) {
        let described = Dictionary(descriptions.map { ($0.ref.name.sqliteFolded, $0) }) { first, _ in first }
        self.init(
            names.map { name in
                guard let table = described[name.sqliteFolded] else { return Table(name: name, columns: [], primaryKey: [], foreignKeys: []) }
                return Table(
                    name: name, columns: table.browsableColumns.map(\.name),
                    primaryKey: table.columns.filter { $0.primaryKeyPosition > 0 }.sorted { $0.primaryKeyPosition < $1.primaryKeyPosition }
                        .map(\.name),
                    foreignKeys: table.foreignKeys)
            })
    }

    private init(_ tables: [Table]) {
        self.tables = tables
        indexes = Dictionary(tables.enumerated().map { ($1.name.sqliteFolded, $0) }) { first, _ in first }
    }

    func table(named name: String) -> Table? { indexes[name.sqliteFolded].map { tables[$0] } }

    /// How completions are going to be chosen.
    public enum Style: Sendable {
        /// From a menu, for the word being typed.
        case menu
        /// One tap after another. There are also commas, operators and what can follow a word that's
        /// complete.
        case taps
    }

    /// What fits at `cursor`, a position in `sql` in UTF-16 units, best first.
    public func completions(in sql: String, at cursor: Int, style: Style, limit: Int = 40) -> [SQLCompletion] {
        // A text view's string isn't, and reading it is slow.
        var sql = sql
        sql.makeContiguousUTF8()
        guard let position = SQLCursor(sql, at: cursor) else { return [] }
        let completer = SQLCompleter(catalog: self, position: position, style: style)
        return Array(completer.completions().prefix(limit))
    }

    /// What's typed of the word that ends at `cursor`, with its opening quote, in UTF-16 units.
    public static func partialWord(in sql: String, at cursor: Int) -> Range<Int> {
        SQLCursor(sql, at: cursor).map { $0.replacing.lowerBound..<cursor } ?? cursor..<cursor
    }

    /// `name` as typed in SQL: bare when it can be, otherwise in double quotes.
    public static func identifier(_ name: String) -> String {
        let isBare =
            name.unicodeScalars.first.map { $0.isASCII && SQLToken.isNameScalar($0) && !("0"..."9").contains($0) && $0 != "$" } == true
            && name.unicodeScalars.allSatisfy { $0.isASCII && SQLToken.isNameScalar($0) }
        return isBare && !SQLToken.keywords.contains(name.uppercased()) ? name : name.sqlIdentifier
    }

    /// SQLite's common core, aggregate, date and JSON functions, the likeliest first.
    static let functions = [
        "count", "sum", "avg", "min", "max", "round", "lower", "upper", "length", "coalesce", "ifnull", "substr", "replace", "trim",
        "date", "datetime", "strftime", "time", "julianday", "unixepoch", "abs", "char", "concat", "format", "group_concat", "hex", "iif",
        "instr", "json", "json_array", "json_array_length", "json_extract", "json_group_array", "json_group_object", "json_object",
        "json_type", "ltrim", "nullif", "printf", "quote", "random", "rtrim", "sign", "string_agg", "total", "typeof", "unhex", "unicode",
        "zeroblob",
        // Only over a window.
        "row_number", "rank", "dense_rank", "lag", "lead", "first_value", "last_value", "ntile",
    ]

    /// Those that return rows, and their columns.
    static let tableFunctions = [
        "json_each": ["key", "value", "type", "atom", "id", "parent", "fullkey", "path"],
        "json_tree": ["key", "value", "type", "atom", "id", "parent", "fullkey", "path"],
    ]
}

/// The statement a cursor is in, in words, with the one being typed taken out.
struct SQLCursor {
    /// The words before the cursor and after it, up to the statement's semicolons.
    var words: [SQLWord]
    /// How many of ``words`` are before the cursor.
    var index: Int
    /// What's typed of the word at the cursor, without an opening quote.
    var partial = ""
    /// The word at the cursor, if it could also be complete.
    var partialWord: SQLWord?
    var isQuoted = false
    /// Whether the cursor is in a string that has no end yet.
    var isInString = false
    /// What to replace, and where the cursor is, in UTF-16 units.
    var replacing: Range<Int>
    /// Where the space before the cursor starts.
    var spaceStart: Int
    /// Whether there's space, or nothing, before the cursor.
    var followsSpace: Bool
    /// Whether a space can go after the cursor.
    var takesSpace: Bool

    /// `nil` in a comment, in a number, or in the middle of a word.
    init?(_ sql: String, at cursor: Int) {
        guard let caret = sql.utf16.index(sql.utf16.startIndex, offsetBy: cursor, limitedBy: sql.utf16.endIndex)?.samePosition(in: sql)
        else { return nil }
        var before = SQLToken.tokens(in: String(sql[..<caret]))
        before = Array(before[((before.lastIndex { $0.kind == .symbol && $0.text == ";" }).map { $0 + 1 } ?? 0)...])
        let next = sql[caret...].unicodeScalars.first
        replacing = cursor..<cursor
        spaceStart = cursor
        followsSpace = true
        takesSpace = next.map { !" \t,;.()".unicodeScalars.contains($0) } ?? true
        var rest = sql[caret...]
        if let last = before.last {
            followsSpace = last.kind == .whitespace
            if last.kind == .whitespace { spaceStart -= last.text.utf16.count }
            switch last.kind {
            case .name, .keyword:
                guard next.map(SQLToken.isNameScalar) != true else { return nil }
                partial = String(last.text)
                partialWord = SQLWord(token: last)
            case .quotedName where !last.isTerminated:
                partial = String(last.text.dropFirst())
                isQuoted = true
                // An editor that closes quotes itself.
                if rest.first == "\"" || rest.first == "]" || rest.first == "`" {
                    rest = rest.dropFirst()
                    replacing = cursor..<cursor + 1
                }
            case .string where !last.isTerminated: isInString = true
            case .comment where !last.isTerminated || last.text.hasPrefix("--"): return nil
            case .number, .parameter:
                guard next.map(SQLToken.isNameScalar) != true else { return nil }
            default: break
            }
            if !partial.isEmpty || isQuoted {
                replacing = cursor - last.text.utf16.count..<replacing.upperBound
                before.removeLast()
            }
        }
        // The rest of a string that has no end isn't SQL yet.
        let after = isInString ? [] : SQLToken.tokens(in: String(rest)).prefix { !($0.kind == .symbol && $0.text == ";") }
        func words(_ tokens: some Sequence<SQLToken>) -> [SQLWord] {
            tokens.filter { $0.kind != .whitespace && $0.kind != .comment }.map { SQLWord(token: $0) }
        }
        let beforeWords = words(before)
        // The name that will go after a `.`, without which `b. FROM` has a column named FROM.
        let missing = beforeWords.last?.isSymbol(".") == true ? [SQLWord(token: SQLToken(kind: .name, text: ""))] : []
        self.words = beforeWords + missing + words(after)
        index = beforeWords.count
        self.words.resolveKeywords()
    }

    /// The same place once the word at the cursor is complete, with a space after it.
    var afterWord: SQLCursor? {
        guard let partialWord else { return nil }
        var cursor = self
        cursor.words.insert(partialWord, at: index)
        cursor.words.resolveKeywords()
        cursor.index += 1
        cursor.partial = ""
        cursor.partialWord = nil
        cursor.replacing = replacing.upperBound..<replacing.upperBound
        cursor.spaceStart = replacing.upperBound
        cursor.followsSpace = false
        return cursor
    }
}
