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
    var sql: String {
        didSet {
            guard sql != oldValue else { return }
            moveDiagnostics(from: oldValue)
            onChange?()
        }
    }
    private(set) var status = Status.idle
    /// What was wrong with the SQL that failed to run, until it changes.
    private(set) var failure: SQLDiagnostic?
    private(set) var result: Result?
    /// What SQLite won't accept in the SQL, to underline. While it's being typed, what's still being
    /// typed isn't among them.
    private(set) var diagnostics: [SQLDiagnostic] = []
    /// The one the cursor is at, or else the first in its statement.
    private(set) var currentDiagnostic: SQLDiagnostic?
    @ObservationIgnored private var allDiagnostics: [SQLDiagnostic] = []
    private(set) var replacement: Replacement?
    #if !os(macOS)
    /// Whether its SQL is being edited.
    var isFocused = false { didSet { if isFocused != oldValue { updateVisibleDiagnostics() } } }
    /// Whether completions cover the bottom of the editor.
    var showsCompletions = false
    /// The requests for focus already met, so an editor made again, as after a rotation, doesn't
    /// repeat the last one.
    @ObservationIgnored var metFocusRequests = 0
    #endif
    /// Bumped to move keyboard focus to the editor.
    private(set) var focusRequests = 0
    /// The editor's selection, in UTF-16 units, kept while something else is showing.
    @ObservationIgnored var selectedRange = NSRange(location: 0, length: 0) {
        didSet { if selectedRange != oldValue, !allDiagnostics.isEmpty { updateVisibleDiagnostics() } }
    }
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
    func statementToRun() -> String { (sql as NSString).substring(with: rangeToRun) }

    private var rangeToRun: NSRange {
        let text = sql as NSString
        let selection = NSIntersectionRange(selectedRange, NSRange(location: 0, length: text.length))
        if selection.length > 0, !text.substring(with: selection).allSatisfy(\.isWhitespace) { return selection }
        return rangeOfStatement ?? NSRange(location: 0, length: text.length)
    }

    /// The statement around the cursor.
    private var rangeOfStatement: NSRange? {
        let location = min(selectedRange.location, (sql as NSString).length)
        guard let caret = Range(NSRange(location: location, length: 0), in: sql)?.lowerBound else { return nil }
        return SQLScript.statement(at: caret, in: sql).map { NSRange($0, in: sql) }
    }

    // MARK: Diagnostics

    func show(_ diagnostics: [SQLDiagnostic]) {
        allDiagnostics = diagnostics
        updateVisibleDiagnostics()
    }

    /// Replaces the part of the SQL that `fix` corrects, as one change that Undo reverts.
    func apply(_ fix: SQLDiagnostic.Fix) {
        let length = (sql as NSString).length
        guard fix.range.upperBound <= length else { return }
        let text = (sql as NSString).replacingCharacters(in: NSRange(fix.range), with: fix.text)
        var cursor = min(selectedRange.location, length)
        if cursor >= fix.range.upperBound {
            cursor += fix.text.utf16.count - fix.range.count
        } else if cursor > fix.range.lowerBound {
            cursor = fix.range.lowerBound + fix.text.utf16.count
        }
        sql = text
        replacement = Replacement(text: text, cursor: cursor)
        if case .failed = status { status = .idle }
    }

    private func updateVisibleDiagnostics() {
        #if os(macOS)
        let isEditing = true
        #else
        let isEditing = isFocused
        #endif
        let statement = rangeOfStatement.map { $0.location...NSMaxRange($0) }
        let cursor = selectedRange.location
        let visible = allDiagnostics.filter { diagnostic in
            // What failed to run stays marked until it's changed.
            guard isEditing, diagnostic != failure else { return true }
            let isInStatement = statement?.contains(diagnostic.range.lowerBound) == true
            return !(diagnostic.isUnfinished && isInStatement) && diagnostic.range.upperBound != cursor
        }
        if diagnostics != visible { diagnostics = visible }
        let current =
            visible.first { $0.range.lowerBound <= cursor && cursor <= $0.range.upperBound }
            ?? visible.first { statement?.contains($0.range.lowerBound) == true }
        if currentDiagnostic != current { currentDiagnostic = current }
    }

    /// Keeps the diagnostics by their words until the SQL is checked again, except where it changed.
    private func moveDiagnostics(from old: String) {
        failure = nil
        guard !allDiagnostics.isEmpty else { return }
        let (before, after) = (Array(old.utf16), Array(sql.utf16))
        let start = zip(before, after).prefix { $0 == $1 }.count
        let end = zip(before.reversed(), after.reversed()).prefix { $0 == $1 }.count
        let changed = start...max(before.count - end, start)
        let shift = after.count - before.count
        allDiagnostics = allDiagnostics.compactMap { diagnostic in
            var diagnostic = diagnostic
            if diagnostic.range.upperBound < changed.lowerBound { return diagnostic }
            guard diagnostic.range.lowerBound > changed.upperBound else { return nil }
            diagnostic.range = diagnostic.range.lowerBound + shift..<diagnostic.range.upperBound + shift
            // Its fix may be on the other side of the change. The next check brings it back.
            diagnostic.fix = nil
            return diagnostic
        }
        updateVisibleDiagnostics()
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

    /// Lays out the SQL as one change that Undo reverts, keeping the cursor by the same text.
    func format() {
        let text = SQLFormatter.format(sql)
        guard text != sql else { return }
        let cursor = SQLFormatter.cursor(selectedRange.location, in: sql, formattedAs: text)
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

    /// - Parameter diagnostics: What's wrong with the SQL, if it hasn't changed since it ran.
    func fail(_ message: String, diagnostics: [SQLDiagnostic]? = nil) {
        let range = rangeToRun
        failure = diagnostics?.first { range.location <= $0.range.lowerBound && $0.range.lowerBound <= NSMaxRange(range) }
        status = .failed(failure?.message ?? message)
        task = nil
        if let diagnostics { show(diagnostics) }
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
