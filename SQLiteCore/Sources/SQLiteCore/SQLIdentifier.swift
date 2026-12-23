extension String {
    /// The receiver as a double-quoted SQL identifier, with embedded `"` doubled.
    ///
    /// Use this instead of GRDB's `quotedDatabaseIdentifier`, which (as of GRDB 7.12) wraps
    /// the string in quotes without escaping quotes inside it. A browser has to handle
    /// whatever table and column names a user's database contains.
    public var sqlIdentifier: String {
        "\"" + replacing("\"", with: "\"\"") + "\""
    }

    /// The name with only ASCII letters lowercased, which is how SQLite compares table and column
    /// names: `ID` and `id` are the same name, `É` and `é` are not.
    public var sqliteFolded: String {
        String(decoding: utf8.map { (65...90).contains($0) ? $0 + 32 : $0 }, as: UTF8.self)
    }

    /// Whether SQLite treats the two as the same table or column name.
    public func isSameSQLName(as other: String) -> Bool {
        self == other || sqliteFolded == other.sqliteFolded
    }
}
