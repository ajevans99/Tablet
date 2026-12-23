import Foundation
public import GRDB

/// A browse request: which rows of one table or view to show, and in what order.
///
/// `QuerySpec` is plain data (`Codable`, `Sendable`), so the same value can drive the grid, be
/// saved and restored with a window, and later come from a saved query or an intent. It never
/// contains SQL: ``BrowseQuery/init(_:spec:)`` compiles it against the table's description into
/// parameterized SQL, with every identifier quoted and every value bound.
public struct QuerySpec: Sendable, Hashable, Codable {
    public var table: TableRef
    /// The columns to show, in order. `nil` shows every column `SELECT *` would.
    public var columns: [String]?
    /// Every filter must match (they're combined with `AND`).
    public var filters: [Filter]
    /// Sort terms, most significant first. Ties are broken by the row key, so the order is total.
    public var sort: [SortSpec]
    /// Shows at most this many rows.
    public var limit: Int?

    public init(table: TableRef, columns: [String]? = nil, filters: [Filter] = [], sort: [SortSpec] = [], limit: Int? = nil) {
        self.table = table
        self.columns = columns
        self.filters = filters
        self.sort = sort
        self.limit = limit
    }

    /// Whether the rows are a subset of the table, so its row count doesn't apply.
    public var isFiltered: Bool { !filters.isEmpty || limit != nil }
}

/// One condition on a column, or on any column.
///
/// `value` is what a person would type. It's interpreted with the column's type affinity when
/// compiled: `amount > 10` compares numbers for a `REAL` column, `name = 007` compares text for a
/// `TEXT` column, and a number typed for a column without a declared type is compared as a
/// number. For a column declared `BOOLEAN`, `true`/`false`/`yes`/`no` mean 1 and 0.
///
/// A filter made from a value in the database (``init(column:equalTo:)``, as when following a
/// foreign key) sets ``storageClass`` instead, and compares the value as it was stored.
public struct Filter: Sendable, Hashable, Codable {
    public enum Comparison: String, Sendable, Hashable, Codable, CaseIterable {
        /// Case-insensitive for ASCII letters (SQLite's `LIKE`).
        case contains, doesNotContain, beginsWith, endsWith
        case equals, notEquals
        case lessThan, lessThanOrEqual, greaterThan, greaterThanOrEqual
        case isNull, isNotNull
        /// Empty TEXT or an empty BLOB, but not NULL.
        case isEmpty, isNotEmpty

        /// Whether the comparison ignores ``Filter/value``.
        public var isUnary: Bool {
            switch self {
            case .isNull, .isNotNull, .isEmpty, .isNotEmpty: true
            default: false
            }
        }
    }

    /// The column to test, or `nil` to match a row when any of its columns matches.
    public var column: String?
    public var comparison: Comparison
    public var value: String
    /// When set, ``value`` is read as exactly this storage class rather than as typed text:
    /// `42` is the INTEGER 42, `00123` stays TEXT even for a column without a declared type
    /// (where a typed number is compared as a number), and a BLOB is written as hexadecimal
    /// digits. SQLite still applies the column's affinity, as it does when it compares a foreign
    /// key with the key it refers to.
    public var storageClass: StorageClass?
    /// For an equality test, the collating sequence to compare with instead of the column's:
    /// `NOCASE` or `RTRIM`, as when finding the rows whose key refers to a row through a
    /// `NOCASE` column.
    public var collation: String?

    public init(column: String?, _ comparison: Comparison, _ value: String = "") {
        self.column = column
        self.comparison = comparison
        self.value = value
    }

    /// Matches rows whose `column` equals `value` as stored, such as the value of a foreign key.
    /// `nil` for NULL, which equals nothing.
    public init?(column: String, equalTo value: DatabaseValue) {
        switch value.storage {
        case .null: return nil
        case .int64(let integer): self.init(column: column, .equals, String(integer))
        case .double(let real): self.init(column: column, .equals, "\(real)")
        case .string(let text): self.init(column: column, .equals, text)
        case .blob(let data): self.init(column: column, .equals, data.hexDigits)
        }
        storageClass = value.storageClass
    }

    /// The value to bind when ``storageClass`` is set and ``value`` reads as that class.
    var storedValue: DatabaseValue? {
        switch storageClass {
        case .integer: Int64(value)?.databaseValue
        case .real: Double(value)?.databaseValue
        case .text: value.databaseValue
        case .blob: Data(hexDigits: value)?.databaseValue
        case .null, nil: nil
        }
    }

    /// Matches rows where any column contains `text`.
    public static func anyColumn(contains text: String) -> Filter {
        Filter(column: nil, .contains, text)
    }
}

// MARK: - Compiling

/// A compiled `WHERE` predicate: SQL with `?` placeholders and the values to bind, in order.
struct SQLPredicate: Sendable, Hashable {
    var sql: String
    var arguments: [DatabaseValue]
}

enum FilterCompiler {
    /// `AND` of every filter, or `nil` when there are none.
    static func predicate(for filters: [Filter], columns: [ColumnInfo]) throws(SQLiteCoreError) -> SQLPredicate? {
        guard !filters.isEmpty else { return nil }
        var parts: [String] = []
        var arguments: [DatabaseValue] = []
        for filter in filters {
            let compiled = try predicate(for: filter, columns: columns)
            parts.append(compiled.sql)
            arguments += compiled.arguments
        }
        return SQLPredicate(sql: parts.count == 1 ? parts[0] : parts.map { "(\($0))" }.joined(separator: " AND "), arguments: arguments)
    }

    static func predicate(for filter: Filter, columns: [ColumnInfo]) throws(SQLiteCoreError) -> SQLPredicate {
        let visible = columns.filter { $0.hidden != 1 }
        if let name = filter.column {
            guard let column = visible.first(where: { $0.name == name }) ?? visible.first(where: { $0.name.lowercased() == name.lowercased() })
            else { throw .unknownColumn(name) }
            return predicate(filter, column: column)
        }
        // Any column: skip columns declared as BLOB, whose bytes aren't text to search.
        let searched = visible.filter { $0.presentation != .blob }
        guard !searched.isEmpty else { return SQLPredicate(sql: "0", arguments: []) }
        var parts: [String] = []
        var arguments: [DatabaseValue] = []
        for column in searched {
            let compiled = predicate(filter, column: column)
            parts.append(compiled.sql)
            arguments += compiled.arguments
        }
        // Negative tests must hold for every column; positive ones for at least one.
        let joiner =
            switch filter.comparison {
            case .doesNotContain, .notEquals, .isNotNull, .isNotEmpty: " AND "
            default: " OR "
            }
        return SQLPredicate(sql: parts.count == 1 ? parts[0] : parts.map { "(\($0))" }.joined(separator: joiner), arguments: arguments)
    }

    private static func predicate(_ filter: Filter, column: ColumnInfo) -> SQLPredicate {
        let c = column.name.sqlIdentifier
        let escaped = escapeLike(filter.value)
        switch filter.comparison {
        case .contains:
            return SQLPredicate(sql: "\(c) LIKE ? ESCAPE '\\'", arguments: ["%\(escaped)%".databaseValue])
        case .doesNotContain:
            return SQLPredicate(sql: "(\(c) IS NULL OR \(c) NOT LIKE ? ESCAPE '\\')", arguments: ["%\(escaped)%".databaseValue])
        case .beginsWith:
            return SQLPredicate(sql: "\(c) LIKE ? ESCAPE '\\'", arguments: ["\(escaped)%".databaseValue])
        case .endsWith:
            return SQLPredicate(sql: "\(c) LIKE ? ESCAPE '\\'", arguments: ["%\(escaped)".databaseValue])
        case .equals:
            return SQLPredicate(sql: "\(c) = ?\(collate(filter))", arguments: [bind(filter, for: column)])
        case .notEquals:
            // People expect "is not 5" to include rows with no value; SQL's `<>` would drop them.
            return SQLPredicate(sql: "(\(c) IS NULL OR \(c) <> ?)", arguments: [bind(filter, for: column)])
        case .lessThan:
            return SQLPredicate(sql: "\(c) < ?", arguments: [bind(filter, for: column)])
        case .lessThanOrEqual:
            return SQLPredicate(sql: "\(c) <= ?", arguments: [bind(filter, for: column)])
        case .greaterThan:
            return SQLPredicate(sql: "\(c) > ?", arguments: [bind(filter, for: column)])
        case .greaterThanOrEqual:
            return SQLPredicate(sql: "\(c) >= ?", arguments: [bind(filter, for: column)])
        case .isNull:
            return SQLPredicate(sql: "\(c) IS NULL", arguments: [])
        case .isNotNull:
            return SQLPredicate(sql: "\(c) IS NOT NULL", arguments: [])
        case .isEmpty:
            // Comparing with literals reads no payload beyond what the comparison needs.
            return SQLPredicate(sql: "\(c) IN ('', x'')", arguments: [])
        case .isNotEmpty:
            return SQLPredicate(sql: "(\(c) IS NULL OR \(c) NOT IN ('', x''))", arguments: [])
        }
    }

    /// ` COLLATE NOCASE` or ` COLLATE RTRIM` for a filter that asks for one; SQLite's other
    /// built-in, `BINARY`, is the default, and another an app defined wouldn't be available here.
    private static func collate(_ filter: Filter) -> String {
        switch filter.collation?.uppercased() {
        case "NOCASE": " COLLATE NOCASE"
        case "RTRIM": " COLLATE RTRIM"
        default: ""
        }
    }

    /// Escapes `LIKE` wildcards so the value matches literally (with `ESCAPE '\'`).
    static func escapeLike(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.utf8.count)
        for character in value {
            if character == "\\" || character == "%" || character == "_" {
                result.append("\\")
            }
            result.append(character)
        }
        return result
    }

    /// The value to bind for a comparison with `column`: a stored value as it was stored, or
    /// typed text as described below.
    static func bind(_ filter: Filter, for column: ColumnInfo) -> DatabaseValue {
        filter.storedValue ?? bind(filter.value, for: column)
    }

    /// The value to bind for text typed for `column`.
    ///
    /// A bound parameter has no affinity, so SQLite converts it with the column's affinity when
    /// the column has `INTEGER`, `REAL`, `NUMERIC` or `TEXT` affinity, and binding the typed text
    /// is right. A column without a declared type (BLOB affinity) converts nothing, so a number
    /// typed for it is bound as a number.
    static func bind(_ value: String, for column: ColumnInfo) -> DatabaseValue {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if column.presentation == .boolean {
            switch trimmed.lowercased() {
            case "true", "yes": return 1.databaseValue
            case "false", "no": return 0.databaseValue
            default: break
            }
        }
        if column.affinity == .blob {
            if let integer = Int64(trimmed) { return integer.databaseValue }
            if let real = Double(trimmed), real.isFinite { return real.databaseValue }
        }
        return value.databaseValue
    }
}

// MARK: - Parsing typed filters

extension Filter {
    /// Parses a filter typed in a search field, such as `amount > 100`, `name contains bob`,
    /// `note is null`, `"order id" = 7` or `title: dune` (a shorthand for "contains").
    ///
    /// The column must be one of `columns` (matched case-insensitively; quote names that contain
    /// spaces or operators, or type them as they are). Returns `nil` when the text doesn't
    /// start with a known column followed by an operator; callers usually fall back to
    /// ``anyColumn(contains:)``.
    public init?(parsing text: String, columns: [String]) {
        let input = text.trimmingCharacters(in: .whitespaces)
        guard !input.isEmpty, let (column, rest) = Self.matchColumn(input, columns: columns) else { return nil }
        guard let (comparison, value) = Self.matchComparison(rest) else { return nil }
        if !comparison.isUnary, value.isEmpty { return nil }
        self.init(column: column, comparison, value)
    }

    /// The column at the start of `text` and what follows it.
    private static let closingQuotes: [Character: Character] = ["\"": "\"", "`": "`", "[": "]"]

    private static func matchColumn(_ text: String, columns: [String]) -> (String, Substring)? {
        if let open = text.first, let close = closingQuotes[open] {
            let body = text.dropFirst()
            guard let end = body.firstIndex(of: close) else { return nil }
            let name = String(body[..<end])
            guard let column = columns.first(where: { $0 == name }) ?? columns.first(where: { $0.lowercased() == name.lowercased() })
            else { return nil }
            return (column, body[body.index(after: end)...])
        }
        // Longest names first, so `created at` wins over `created`.
        for column in columns.sorted(by: { $0.count > $1.count }) {
            guard text.count >= column.count else { continue }
            let prefix = text.prefix(column.count)
            guard prefix.lowercased() == column.lowercased() else { continue }
            let rest = text.dropFirst(column.count)
            // The name must end at a word boundary: a space, an operator or the colon shorthand.
            if let next = rest.first, next.isLetter || next.isNumber || next == "_" { continue }
            return (column, rest)
        }
        return nil
    }

    private static let symbolOperators: [(String, Comparison)] = [
        ("!=", .notEquals), ("<>", .notEquals), ("==", .equals), ("<=", .lessThanOrEqual), (">=", .greaterThanOrEqual),
        ("!~", .doesNotContain), ("=", .equals), ("<", .lessThan), (">", .greaterThan), ("~", .contains), (":", .contains),
    ]

    private static let wordOperators: [(String, Comparison)] = [
        ("is not null", .isNotNull), ("is null", .isNull), ("is not empty", .isNotEmpty), ("is empty", .isEmpty),
        ("does not contain", .doesNotContain), ("doesn't contain", .doesNotContain), ("not contains", .doesNotContain),
        ("contains", .contains), ("begins with", .beginsWith), ("starts with", .beginsWith), ("ends with", .endsWith),
        ("is not", .notEquals), ("is", .equals),
    ]

    private static func matchComparison(_ rest: Substring) -> (Comparison, String)? {
        let trimmed = rest.drop(while: \.isWhitespace)
        for (symbol, comparison) in symbolOperators where trimmed.hasPrefix(symbol) {
            return (comparison, unquote(trimmed.dropFirst(symbol.count)))
        }
        // Word operators need whitespace before them ("name is null", not "nameis null").
        guard trimmed.startIndex != rest.startIndex else { return nil }
        let lowered = trimmed.lowercased()
        for (words, comparison) in wordOperators where lowered.hasPrefix(words) {
            let after = trimmed.dropFirst(words.count)
            if comparison.isUnary {
                guard after.allSatisfy(\.isWhitespace) else { continue }
                return (comparison, "")
            }
            guard after.first?.isWhitespace == true else { continue }
            return (comparison, unquote(after))
        }
        return nil
    }

    /// Trims spaces and one pair of matching quotes, which let a value keep its own spaces.
    private static func unquote(_ value: Substring) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        for quote in ["\"", "'", "“"] where trimmed.hasPrefix(quote) && trimmed.count >= 2 {
            let close = quote == "“" ? "”" : quote
            if trimmed.hasSuffix(close) { return String(trimmed.dropFirst().dropLast()) }
        }
        return trimmed
    }
}
