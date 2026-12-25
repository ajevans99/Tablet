import Foundation
import Observation
import SQLiteCore

/// One query in the sidebar: its text, and the rows it last returned.
@Observable
final class QueryEditor: Identifiable {
    enum Status: Equatable {
        case idle
        case running
        case failed(String)
    }

    /// The rows of the statement that ran last, in a grid that pages, sorts and filters them.
    struct Result {
        var grid: GridModel
        var prepared: PreparedQuery
        /// How long until the first rows were ready.
        var elapsed: Duration
    }

    /// Text that replaces the editor's as one change that Undo reverts (a History item).
    struct Replacement: Equatable {
        let id = UUID()
        var text: String
        /// Where to put the cursor, or the end.
        var cursor: Int?
    }

    let id: UUID
    var name: String { didSet { if name != oldValue { onChange?() } } }
    var sql: String { didSet { if sql != oldValue { onChange?() } } }
    private(set) var status = Status.idle
    private(set) var result: Result?
    private(set) var replacement: Replacement?
    #if !os(macOS)
    /// Whether its SQL is being edited.
    var isFocused = false
    /// The requests for focus already met, so an editor made again, as after a rotation, doesn't
    /// repeat the last one.
    @ObservationIgnored var metFocusRequests = 0
    #endif
    /// Bumped to move keyboard focus to the editor.
    private(set) var focusRequests = 0
    /// The editor's selection, in UTF-16 units, kept while something else is showing.
    @ObservationIgnored var selectedRange = NSRange(location: 0, length: 0)
    /// Each query has its own undo history, so Undo never reaches into another query's text.
    @ObservationIgnored let undoManager = UndoManager()
    /// What Apple Intelligence is doing for the query.
    let assistant = QueryAssistant()
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var task: Task<Void, Never>?

    init(_ saved: SavedQuery) {
        id = saved.id
        name = saved.name
        sql = saved.sql
    }

    var saved: SavedQuery { SavedQuery(id: id, name: name, sql: sql) }
    var isRunning: Bool { status == .running }

    /// What Run runs: the selected text, or else the statement around the cursor.
    func statementToRun() -> String {
        let text = sql as NSString
        let selection = NSIntersectionRange(selectedRange, NSRange(location: 0, length: text.length))
        if selection.length > 0, !text.substring(with: selection).allSatisfy(\.isWhitespace) {
            return text.substring(with: selection)
        }
        guard let caret = Range(NSRange(location: min(selectedRange.location, text.length), length: 0), in: sql)?.lowerBound,
            let statement = SQLScript.statement(at: caret, in: sql)
        else { return sql }
        return String(sql[statement])
    }

    func replaceText(with text: String) {
        sql = text
        replacement = Replacement(text: text)
    }

    var isBlank: Bool { SQLScript.statements(in: sql).isEmpty }

    /// The statement at the cursor, for a described change. `nil` when there's nothing to change:
    /// no SQL, or only the `SELECT` of a whole table that a new query starts with.
    var statementToChange: (sql: String, range: Range<String.Index>)? {
        let statements = SQLScript.statements(in: sql)
        let location = min(selectedRange.location, (sql as NSString).length)
        guard let caret = Range(NSRange(location: location, length: 0), in: sql)?.lowerBound,
            let range = SQLScript.statement(at: caret, in: sql) ?? statements.last
        else { return nil }
        let statement = String(sql[range])
        let isStarter = statements.count == 1 && statement.wholeMatch(of: #/(?i)\s*SELECT \* FROM (?:"[^"]+"|\w+)[\s;]*/#) != nil
        return isStarter ? nil : (statement, range)
    }

    /// Replaces the statement at `range`, or all the text, as one change that Undo reverts.
    func replaceStatement(_ range: Range<String.Index>?, with statement: String) {
        guard let range else { return replaceText(with: statement + "\n") }
        var text = sql
        text.replaceSubrange(range, with: statement)
        let cursor = NSRange(sql.startIndex..<range.lowerBound, in: sql).length + (statement as NSString).length
        sql = text
        replacement = Replacement(text: text, cursor: cursor)
    }

    func requestFocus() { focusRequests += 1 }

    func begin(_ task: Task<Void, Never>) {
        self.task?.cancel()
        self.task = task
        status = .running
    }

    func finish(_ result: Result) {
        self.result?.grid.stop()
        self.result = result
        status = .idle
        task = nil
    }

    func fail(_ message: String) {
        status = .failed(message)
        task = nil
    }

    /// Stops a statement that's still running; the rows from before stay.
    func cancel() {
        task?.cancel()
        task = nil
        if status == .running { status = .idle }
    }

    /// Stops everything, for a query that's being deleted or a window that's closing.
    func close() {
        cancel()
        assistant.stop()
        result?.grid.stop()
    }
}

/// Names a query's editor completes: tables and views, their columns, keywords and functions.
nonisolated struct SQLCompletionCatalog {
    var tables: [String] = []
    /// Column names by lowercased table name.
    var columns: [String: [String]] = [:]

    /// Completions for `partial`, the identifier being typed (it may start with `"`).
    /// `qualifier` is the name before a `.`, a table or an alias declared in `statement`.
    func completions(partial: String, qualifier: String?, statement: String) -> [String] {
        let quoted = partial.hasPrefix("\"")
        let typed = (quoted ? String(partial.dropFirst()) : partial).lowercased()
        func matches(_ name: String) -> Bool { typed.isEmpty || name.lowercased().hasPrefix(typed) }
        func name(_ identifier: String) -> String { quoted ? identifier.sqlIdentifier : Self.identifier(identifier) }
        let aliases = Self.aliases(in: statement)
        if let qualifier {
            let table = aliases[qualifier.lowercased()] ?? qualifier
            return (columns[table.lowercased()] ?? []).filter(matches).map(name)
        }
        guard !typed.isEmpty else { return [] }
        var result: [String] = []
        var seen = Set<String>()
        func add(_ completion: String) {
            if seen.insert(completion.lowercased()).inserted { result.append(completion) }
        }
        // Columns of the tables the statement reads come first: they're what's usually wanted.
        let referenced = Set(aliases.values.map { $0.lowercased() })
        for table in referenced.sorted() {
            for column in columns[table] ?? [] where matches(column) { add(name(column)) }
        }
        for table in tables where matches(table) { add(name(table)) }
        if !quoted {
            let uppercase = partial != partial.lowercased()
            for keyword in Self.keywords where matches(keyword) { add(uppercase ? keyword : keyword.lowercased()) }
            for function in Self.functions where matches(function) { add(function) }
        }
        for (table, names) in columns.sorted(by: { $0.key < $1.key }) where !referenced.contains(table) {
            for column in names where matches(column) { add(name(column)) }
        }
        return Array(result.prefix(200))
    }

    /// `name` as typed in SQL: bare when it can be, otherwise in double quotes.
    static func identifier(_ name: String) -> String {
        let isBare =
            name.first.map { $0.isASCII && ($0.isLetter || $0 == "_") } == true
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
        return isBare && !SQLHighlighter.keywords.contains(name.uppercased()) ? name : name.sqlIdentifier
    }

    /// The tables a statement reads, by lowercased name and by alias: `FROM orders o` maps
    /// both `orders` and `o` to `orders`.
    static func aliases(in statement: String) -> [String: String] {
        let pattern =
            #/(?i)\b(?:FROM|JOIN)\s+("(?:[^"]|"")+"|\[[^\]]+\]|`[^`]+`|[A-Za-z_][A-Za-z0-9_$]*)(?:\s+(?:AS\s+)?([A-Za-z_][A-Za-z0-9_$]*))?/#
        var result: [String: String] = [:]
        for match in statement.matches(of: pattern) {
            var table = String(match.output.1)
            if let first = table.first, "\"[`".contains(first) {
                table = String(table.dropFirst().dropLast()).replacing("\"\"", with: "\"")
            }
            result[table.lowercased()] = table
            if let alias = match.output.2.map(String.init), !SQLHighlighter.keywords.contains(alias.uppercased()) {
                result[alias.lowercased()] = table
            }
        }
        return result
    }

    static let keywords = SQLHighlighter.keywords.sorted()

    /// SQLite's common core, aggregate, date and JSON functions.
    static let functions = [
        "abs", "avg", "char", "coalesce", "count", "date", "datetime", "format", "glob", "group_concat", "hex", "iif",
        "ifnull", "instr", "json", "json_array", "json_array_length", "json_each", "json_extract", "json_group_array",
        "json_group_object", "json_object", "json_tree", "json_type", "julianday", "length", "like", "lower", "ltrim",
        "max", "min", "nullif", "printf", "quote", "random", "replace", "round", "rtrim", "sign", "strftime",
        "string_agg", "substr", "substring", "sum", "time", "total", "trim", "typeof", "unhex", "unicode", "unixepoch",
        "upper", "zeroblob",
    ]
}
