public import Foundation
public import SQLiteCore

/// What the MCP tools need from the app: its open databases, what the user has selected, and a
/// way to show something in a window. The app implements it; tests use a stand-in.
public protocol TabletMCPHost: Sendable {
    /// The databases open in windows, frontmost first.
    func openDatabases() async -> [OpenDatabase]
    /// What the frontmost window shows and has selected, if a database window is open.
    func selection() async -> SelectionSnapshot?
    /// Shows a table (optionally filtered) or runs a query in `database`'s window and brings it
    /// forward. Returns a sentence describing what is showing; throws a ``TabletMCPError`` if it
    /// can't.
    func show(_ request: ShowRequest, in database: OpenDatabase) async throws -> String
}

/// A database open in one of the app's windows.
public struct OpenDatabase: Sendable {
    public var url: URL
    /// The window's connection. The tools read on connections of their own, made from this one,
    /// so they never wait behind the window or slow it down.
    public var database: SQLiteDatabase
    public var isFrontmost: Bool

    public init(url: URL, database: SQLiteDatabase, isFrontmost: Bool) {
        self.url = url
        self.database = database
        self.isFrontmost = isFrontmost
    }

    public var name: String { url.lastPathComponent }
}

/// The rows a window shows and the part of them that's selected.
public struct SelectionSnapshot: Sendable {
    public enum Source: Sendable, Equatable {
        case table(String)
        case query(name: String, sql: String)
    }

    public struct Focus: Sendable, Equatable {
        /// Zero-based row position in the window's order.
        public var row: Int
        public var column: String
        public init(row: Int, column: String) {
            self.row = row
            self.column = column
        }
    }

    public var database: OpenDatabase
    public var source: Source
    /// The rows as the window shows them: its columns, sort and filters.
    public var query: BrowseQuery
    /// The filters, as the filter field shows them (`amount > 10`).
    public var filters: [String]
    public var rowCount: RowCount
    public var focus: Focus?
    public var selectedRowCount: Int
    /// The zero-based positions of the first selected rows (the tools read at most 50), in order.
    public var selectedRows: [Int]
    /// How to read each of ``selectedRows``, matching it by index.
    public var locators: [RowLocator]

    public init(
        database: OpenDatabase, source: Source, query: BrowseQuery, filters: [String], rowCount: RowCount,
        focus: Focus?, selectedRowCount: Int, selectedRows: [Int], locators: [RowLocator]
    ) {
        self.database = database
        self.source = source
        self.query = query
        self.filters = filters
        self.rowCount = rowCount
        self.focus = focus
        self.selectedRowCount = selectedRowCount
        self.selectedRows = selectedRows
        self.locators = locators
    }
}

/// What `show_in_tablet` asked for: a table, optionally filtered, or a query to run.
public struct ShowRequest: Sendable, Equatable {
    public enum Content: Sendable, Equatable {
        /// `filter` is text for the filter field, such as `amount > 10` or `lisbon`.
        case table(String, filter: String?)
        case query(String)
    }

    public var content: Content

    public init(_ content: Content) {
        self.content = content
    }
}

/// A failure a tool reports to the model, which can correct its call and try again.
public struct TabletMCPError: Error, Sendable, Equatable, CustomStringConvertible {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}
