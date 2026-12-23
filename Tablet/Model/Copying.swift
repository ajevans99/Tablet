import AppKit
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
        guard let grid else { return NSSound.beep() }
        var rows = grid.selectedRows
        if rows.isEmpty, let focus = grid.focus { rows = [focus.row] }
        guard !rows.isEmpty else { return NSSound.beep() }
        let query = grid.query
        let database = self.database
        tasks[.copy] = nil

        if format == .cell {
            guard let focus = grid.focus else { return NSSound.beep() }
            let column = grid.columns[focus.column].name
            let locator = grid.copyLocator(forRow: focus.row)
            tasks[.copy] = Task {
                guard let cell = try? await database.fetchCell(query, column: column, at: locator), !Task.isCancelled
                else { return }
                Self.writeToPasteboard(cell.value.copyText, type: nil)
            }
            return
        }

        guard rows.count <= Self.copyLimit else {
            let alert = NSAlert()
            alert.messageText = String(localized: "Too Many Rows to Copy")
            alert.informativeText = String(
                localized:
                    "Tablet can copy up to \(Self.copyLimit.formatted()) rows at a time, and \(rows.count.formatted()) are selected. To save all of them, choose File > Export Rows."
            )
            if let window = NSApp.keyWindow { alert.beginSheetModal(for: window) } else { alert.runModal() }
            return
        }
        let locators = rows.map { grid.copyLocator(forRow: $0) }
        let writer = RowWriter(
            format: format == .json ? .json : .tsv, columns: query.columns, includesHeader: format == .rowsWithColumnNames)
        tasks[.copy] = Task {
            do {
                let values = try await database.fetchValues(query, at: locators)
                let text = await Self.text(values, writer: writer)
                try Task.checkCancellation()
                Self.writeToPasteboard(text, type: format == .json ? .json : .utf8TabSeparatedText)
            } catch is CancellationError {
            } catch {
                NSSound.beep()
            }
        }
    }

    /// Writes the rows off the main thread: 100,000 of them can take a moment.
    @concurrent
    private static func text(_ values: [[DatabaseValue]], writer: RowWriter) async -> String {
        writer.text(values)
    }

    private static func writeToPasteboard(_ text: String, type: UTType?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if let type {
            pasteboard.setString(text, forType: NSPasteboard.PasteboardType(type.identifier))
        }
    }
}
