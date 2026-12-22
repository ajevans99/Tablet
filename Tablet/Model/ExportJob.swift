import AppKit
import Observation
import SQLiteCore
import UniformTypeIdentifiers

/// One export of a table's rows to a file, shown in the status bar while it runs.
@Observable
final class ExportJob {
    enum State: Equatable {
        case running
        case finished(rows: Int)
    }

    let url: URL
    let format: RowFormat
    /// The rows the grid expects the export to write, if known.
    let expectedRows: Int?
    private(set) var rowsWritten = 0
    private(set) var state = State.running
    @ObservationIgnored private var task: Task<Void, Never>?

    init(url: URL, format: RowFormat, expectedRows: Int?) {
        self.url = url
        self.format = format
        self.expectedRows = expectedRows
    }

    func cancel() {
        task?.cancel()
    }

    func showInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Writes `query` on a connection of its own, so browsing carries on meanwhile.
    fileprivate func start(_ query: BrowseQuery, database: SQLiteDatabase, onEnd: @escaping (ExportJob, (any Error)?) -> Void) {
        let url = self.url
        let format = self.format
        task = Task {
            do {
                let connection = try database.makeBackgroundConnection()
                let count = try await connection.export(query, as: format, to: url) { rows in
                    Task { @MainActor in
                        if self.state == .running { self.rowsWritten = rows }
                    }
                }
                rowsWritten = count
                state = .finished(rows: count)
                onEnd(self, nil)
            } catch {
                onEnd(self, error)
            }
        }
    }
}

extension DatabaseSession {
    var isExporting: Bool { export?.state == .running }

    /// Asks where to save, then exports every row the grid's query selects (its filter, sort
    /// and limit) in full.
    func exportRows(as format: RowFormat) {
        guard let grid, !isExporting else { return NSSound.beep() }
        let query = grid.query
        let expected = grid.rowCount.isExact ? grid.rowCount.value : nil
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .json ? .json : format == .tsv ? .tabSeparatedText : .commaSeparatedText]
        panel.nameFieldStringValue = "\(query.table.name).\(format.fileExtension)"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let what = grid.spec.isFiltered ? String(localized: "the rows that match the filter") : String(localized: "every row")
        panel.message = String(localized: "Exports \(what) of “\(query.table.name)”, in the order shown, as \(format.rawValue.uppercased()).")
        panel.prompt = String(localized: "Export")
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            self.startExport(query, as: format, to: url, expectedRows: expected)
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private func startExport(_ query: BrowseQuery, as format: RowFormat, to url: URL, expectedRows: Int?) {
        let job = ExportJob(url: url, format: format, expectedRows: expectedRows)
        export = job
        job.start(query, database: database) { [weak self] job, error in
            guard let self else { return }
            switch error {
            case nil:
                // Leave "Exported" showing for a while, unless another export replaced it.
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(12))
                    if self?.export === job { self?.export = nil }
                }
            case is CancellationError:
                if export === job { export = nil }
            case let error?:
                if export === job { export = nil }
                let alert = NSAlert(error: error)
                alert.messageText = String(localized: "Couldn’t Export “\(url.lastPathComponent)”")
                alert.informativeText = error.localizedDescription
                if let window = NSApp.keyWindow { alert.beginSheetModal(for: window) } else { alert.runModal() }
            }
        }
    }
}
