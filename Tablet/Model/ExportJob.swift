import Observation
import SQLiteCore
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#endif

/// One export of a table's rows to a file, shown while it runs in the Mac's status bar, or in an
/// `ExportCard`.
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

    #if os(macOS)
    func showInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    #else
    /// The finished file's size, such as 2 KB.
    private(set) var fileSize: String?
    #endif

    /// Writes `query` on a connection of its own, so browsing carries on meanwhile.
    fileprivate func start(_ query: BrowseQuery, database: SQLiteDatabase, onEnd: @escaping (ExportJob, (any Error)?) -> Void) {
        let url = self.url
        let format = self.format
        task = Task {
            // Only the latest count matters; the status bar skips any it couldn't show in time.
            let (counts, progress) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(1))
            async let written = Self.write(query, as: format, to: url, from: database, progress: progress)
            for await count in counts { rowsWritten = count }
            do {
                let count = try await written
                rowsWritten = count
                #if !os(macOS)
                fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize?.formatted(.byteCount(style: .file))
                #endif
                state = .finished(rows: count)
                onEnd(self, nil)
            } catch {
                onEnd(self, error)
            }
        }
    }

    /// Ends `progress` when it returns, whether or not the export finished.
    @concurrent
    private static func write(
        _ query: BrowseQuery, as format: RowFormat, to url: URL, from database: SQLiteDatabase,
        progress: AsyncStream<Int>.Continuation
    ) async throws -> Int {
        defer { progress.finish() }
        let connection = try database.makeBackgroundConnection()
        return try await connection.export(query, as: format, to: url) { progress.yield($0) }
    }
}

extension DatabaseSession {
    var isExporting: Bool { export?.state == .running }

    /// Asks where to save, then exports every row the grid's query selects (its filter, sort
    /// and limit) in full. On iPhone, iPad and Apple Vision Pro, exports to a temporary file
    /// first, which a card over the rows then offers to share.
    func exportRows(as format: RowFormat) {
        guard let grid, !isExporting else { return Platform.beep() }
        let query = grid.query
        let expected = grid.rowCount.isExact ? grid.rowCount.value : nil
        #if os(macOS)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .json ? .json : format == .tsv ? .tabSeparatedText : .commaSeparatedText]
        panel.nameFieldStringValue = "\(query.table.name).\(format.fileExtension)"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let what = grid.spec.isFiltered ? String(localized: "the filtered rows") : String(localized: "every row")
        panel.message = String(localized: "Exports \(what) in “\(query.table.name)” as \(format.rawValue.uppercased()), in the order shown.")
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
        #else
        do {
            let url = try TemporaryFiles.makeURL(in: "Exports", name: query.table.name, fileExtension: format.fileExtension)
            startExport(query, as: format, to: url, expectedRows: expected)
        } catch {
            presentAlert(String(localized: "Couldn’t Export “\(query.table.name)”"), message: error.localizedDescription)
        }
        #endif
    }

    private func startExport(_ query: BrowseQuery, as format: RowFormat, to url: URL, expectedRows: Int?) {
        let job = ExportJob(url: url, format: format, expectedRows: expectedRows)
        export = job
        job.start(query, database: database) { [weak self] job, error in
            guard let self else { return }
            switch error {
            case nil:
                Analytics.send(.rowsExported(format))
                Platform.play(.success)
                // Leave the result showing for a while, unless another export replaced it. Without
                // Finder, it's where the file is shared from, so it stays longer.
                #if os(macOS)
                let shownFor = Duration.seconds(12)
                #else
                let shownFor = Duration.seconds(120)
                Platform.announce(String(localized: "Exported “\(url.lastPathComponent)”"))
                #endif
                tasks[.exportStatus] = Task { [weak self] in
                    try? await Task.sleep(for: shownFor)
                    guard !Task.isCancelled else { return }
                    if self?.export === job { self?.export = nil }
                }
            case is CancellationError:
                if export === job { export = nil }
            case let error?:
                if export === job { export = nil }
                presentAlert(String(localized: "Couldn’t Export “\(url.lastPathComponent)”"), message: error.localizedDescription)
            }
        }
    }
}
