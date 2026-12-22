// A throwaway app that answers how the 2027 Document API writes files, which decides whether
// Tablet can ever edit SQLite through it. It edits a text document with undo, waits for
// autosave, saves explicitly, and logs every write. See docs/spike-results.md.
//
//   Probes/DocumentWriteProbe/build.sh && open -n -a .build/Probes/DocumentWriteProbe.app some.tabletprobe
//   log show --last 2m --predicate 'subsystem == "io.github.ajevans99.Tablet.Probe"' --style compact

import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import os

nonisolated let probeLog = Logger(subsystem: "io.github.ajevans99.Tablet.Probe", category: "Probe")

nonisolated func inode(_ url: URL?) -> String {
    guard let url, let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return "none" }
    return "\(attributes[.systemFileNumber] ?? "?")"
}

nonisolated extension UTType {
    static let probe = UTType(exportedAs: "io.github.ajevans99.tablet.probe")
}

nonisolated struct ProbeSnapshot: Sendable {
    var text: String
    var fileURL: URL?
}

@Observable
nonisolated final class ProbeDocument: Document {
    @MainActor var text = ""
    @MainActor @ObservationIgnored let configuration: URLDocumentConfiguration

    @MainActor init(configuration: URLDocumentConfiguration) {
        self.configuration = configuration
    }

    static var readableContentTypes: [UTType] { [.probe] }

    func reader(configuration: sending ReadConfiguration) -> sending Reader { Reader() }
    func writer(configuration: sending WriteConfiguration) -> sending Writer { Writer() }

    nonisolated struct Reader: DocumentReader {
        @concurrent func read(from source: sending URL, progress: consuming Subprogress) async throws -> sending ProbeSnapshot {
            probeLog.notice("PROBE read from=\(source.path, privacy: .public) inode=\(inode(source), privacy: .public)")
            return ProbeSnapshot(text: try String(contentsOf: source, encoding: .utf8), fileURL: source)
        }
    }

    nonisolated struct Writer: DocumentWriter {
        @concurrent func write(snapshot: sending ProbeSnapshot, to destination: sending URL, previous: sending ProbeSnapshot?, progress: consuming Subprogress) async throws {
            let same = destination.standardizedFileURL == snapshot.fileURL?.standardizedFileURL
            probeLog.notice("""
                PROBE write destination=\(destination.path, privacy: .public) fileURL=\(snapshot.fileURL?.path ?? "nil", privacy: .public) \
                sameAsFileURL=\(same) destinationExists=\(FileManager.default.fileExists(atPath: destination.path)) \
                fileInode=\(inode(snapshot.fileURL), privacy: .public) thread=\(Thread.isMainThread ? "main" : "background", privacy: .public)
                """)
            try snapshot.text.write(to: destination, atomically: false, encoding: .utf8)
        }
    }

    @MainActor func snapshot(contentType: UTType) async throws -> sending ProbeSnapshot {
        probeLog.notice("PROBE snapshot fileURL=\(self.configuration.fileURL?.path ?? "nil", privacy: .public)")
        return ProbeSnapshot(text: text, fileURL: configuration.fileURL)
    }

    @MainActor func apply(snapshot: sending ProbeSnapshot, previous: sending ProbeSnapshot?) async throws {
        probeLog.notice("PROBE apply previous=\(previous == nil ? "nil" : "some", privacy: .public)")
        text = snapshot.text
    }
}

struct ProbeView: View {
    @Bindable var document: ProbeDocument
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        TextEditor(text: $document.text)
            .frame(minWidth: 400, minHeight: 300)
            .task { await runScript() }
    }

    private func state(_ label: String) {
        let window = NSApp.windows.first { $0.isVisible && $0.representedURL == document.configuration.fileURL }
            ?? NSApp.keyWindow
        let documents = NSDocumentController.shared.documents.map {
            "\(type(of: $0))(edited=\($0.isDocumentEdited) autosavesInPlace=\(type(of: $0).autosavesInPlace) url=\($0.fileURL?.lastPathComponent ?? "nil"))"
        }
        probeLog.notice("""
            PROBE state \(label, privacy: .public) fileURL=\(document.configuration.fileURL?.path ?? "nil", privacy: .public) \
            inode=\(inode(document.configuration.fileURL), privacy: .public) windowEdited=\(window?.isDocumentEdited ?? false) \
            undoManager=\(undoManager == nil ? "nil" : "present", privacy: .public) canUndo=\(undoManager?.canUndo ?? false) \
            NSDocuments=\(documents.joined(separator: ","), privacy: .public) \
            recents=\(NSDocumentController.shared.recentDocumentURLs.map(\.lastPathComponent).joined(separator: ","), privacy: .public)
            """)
    }

    private func edit(_ suffix: String, registeringUndo: Bool) {
        let old = document.text
        document.text += suffix
        if registeringUndo {
            undoManager?.registerUndo(withTarget: document) { $0.text = old }
        }
    }

    private func runScript() async {
        state("opened")
        try? await Task.sleep(for: .seconds(1))
        edit("\nedit without undo", registeringUndo: false)
        try? await Task.sleep(for: .seconds(1))
        state("after edit without undo")
        edit("\nedit with undo", registeringUndo: true)
        try? await Task.sleep(for: .seconds(1))
        state("after edit with undo")
        // Wait for autosave, then save explicitly through the responder chain.
        try? await Task.sleep(for: .seconds(20))
        state("after waiting 20 s")
        if document.configuration.fileURL != nil {
            NSApp.sendAction(#selector(NSDocument.save(_:)), to: nil, from: nil)
            try? await Task.sleep(for: .seconds(3))
            state("after save")
        }
        probeLog.notice("PROBE done")
    }
}

@main
struct DocumentWriteProbeApp: App {
    var body: some Scene {
        DocumentGroup(editor: { (document: ProbeDocument) in
            ProbeView(document: document)
        }, makeDocument: { configuration, context in
            probeLog.notice("PROBE makeDocument fileURL=\(configuration.fileURL?.path ?? "nil", privacy: .public) context=\(context.description, privacy: .public)")
            return ProbeDocument(configuration: configuration)
        })
    }
}
