extension String {
    /// The receiver as a double-quoted SQL identifier, with embedded `"` doubled.
    ///
    /// Use this instead of GRDB's `quotedDatabaseIdentifier`, which (as of GRDB 7.12) wraps
    /// the string in quotes without escaping quotes inside it. A browser has to handle
    /// whatever table and column names a user's database contains.
    public var sqlIdentifier: String {
        "\"" + replacing("\"", with: "\"\"") + "\""
    }
}
