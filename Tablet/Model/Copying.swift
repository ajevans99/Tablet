import GRDB
import SQLiteCore
import UniformTypeIdentifiers

/// What Copy puts on the clipboard.
enum CopyFormat {
    /// The selected rows as tab-separated values, which spreadsheets paste as cells.
    case rows
    /// The same, after a line of column names.
    case rowsWithColumnNames
    /// The selected rows as a JSON array of objects.
    case json
    /// The focused cell's value as plain text.
    case cell
}

extension DatabaseSession {
    /// More rows than this are better exported than copied.
    static let copyLimit = 100_000

    /// Copies the selected rows, or the focused cell, in full: long text and large BLOBs aren't
    /// cut to the grid's preview.
    func copy(_ format: CopyFormat) {
        guard let grid else { return Platform.beep() }
        var rows = grid.selectedRows
        if rows.isEmpty, let focus = grid.focus { rows = [focus.row] }
        guard !rows.isEmpty else { return Platform.beep() }
        let query = grid.query
        let database = self.database
        tasks[.copy] = nil

        if format == .cell {
            guard let focus = grid.focus else { return Platform.beep() }
            let column = grid.columns[focus.column].name
            let title = grid.columns[focus.column].title
            let locator = grid.copyLocator(forRow: focus.row)
            tasks[.copy] = Task {
                guard let cell = try? await database.fetchCell(query, column: column, at: locator), !Task.isCancelled
                else { return }
                Platform.copy(cell.value.copyText)
                showConfirmation(String(localized: "Copied the value of \(title)"))
            }
            return
        }

        guard rows.count <= Self.copyLimit else {
            #if os(macOS)
            let advice = String(localized: "To save all of them, choose File > Export Rows.")
            #else
            let advice = String(localized: "To save all of them, export the rows.")
            #endif
            presentAlert(
                String(localized: "Too Many Rows to Copy"),
                message: String(
                    localized: "Tablet can copy up to \(Self.copyLimit.formatted()) rows at a time, and \(rows.count.formatted()) are selected. \(advice)"
                )
            )
            return
        }
        let locators = rows.map { grid.copyLocator(forRow: $0) }
        let writer = RowWriter(
            format: format == .json ? .json : .tsv, columns: query.columns, includesHeader: format == .rowsWithColumnNames)
        let confirmation = Self.confirmation(copying: rows.count, as: format)
        tasks[.copy] = Task {
            do {
                let values = try await database.fetchValues(query, at: locators)
                let text = await Self.text(values, writer: writer)
                try Task.checkCancellation()
                Platform.copy(text, as: format == .json ? .json : .utf8TabSeparatedText)
                showConfirmation(confirmation)
            } catch is CancellationError {
            } catch {
                Platform.beep()
            }
        }
    }

    private static func confirmation(copying count: Int, as format: CopyFormat) -> String {
        switch format {
        case .json:
            count == 1 ? String(localized: "Copied 1 row as JSON") : String(localized: "Copied \(count.formatted()) rows as JSON")
        case .rowsWithColumnNames:
            count == 1
                ? String(localized: "Copied 1 row with column names")
                : String(localized: "Copied \(count.formatted()) rows with column names")
        case .rows, .cell:
            count == 1 ? String(localized: "Copied 1 row") : String(localized: "Copied \(count.formatted()) rows")
        }
    }

    /// Writes the rows off the main thread: 100,000 of them can take a moment.
    @concurrent
    private static func text(_ values: [[DatabaseValue]], writer: RowWriter) async -> String {
        writer.text(values)
    }
}
