import Foundation
import SQLiteCore

#if os(macOS)
import AppKit
import SwiftUI
#endif

/// The database windows actions can show, and the tables actions ask windows that are still
/// opening to show.
final class IntentNavigator {
    static let shared = IntentNavigator()

    private struct Entry {
        weak var session: DatabaseSession?
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    /// Tables to show, by the key of the file whose window is opening.
    private var pending: [String: (table: String, expires: ContinuousClock.Instant)] = [:]
    #if os(macOS)
    /// Files opened from a bookmark, which stay accessible while Tablet runs so their windows
    /// can read them again.
    private var accessed: Set<String> = []
    #endif

    func register(_ session: DatabaseSession) {
        entries = entries.filter { $0.value.session != nil }
        entries[ObjectIdentifier(session)] = Entry(session: session)
    }

    func unregister(_ session: DatabaseSession) {
        entries[ObjectIdentifier(session)] = nil
    }

    /// The window's session showing the file at `url`, if one is open.
    func session(showing url: URL) -> DatabaseSession? {
        let key = DatabaseLibrary.key(for: url)
        return entries.values.lazy.compactMap(\.session).first { DatabaseLibrary.key(for: $0.database.url) == key }
    }

    /// The table an action asked the window opening `url` to show first.
    func claimTable(for url: URL) -> String? {
        pending = pending.filter { $0.value.expires > .now }
        return pending.removeValue(forKey: DatabaseLibrary.key(for: url))?.table
    }

    #if !os(macOS)
    /// Throws if ``show(_:table:)`` can't show the database. Apps can't open documents in a
    /// document browser on iPhone, iPad and Apple Vision Pro, so the database must be open.
    func checkCanShow(_ entry: DatabaseLibrary.Entry) throws {
        if session(showing: entry.url) == nil {
            throw IntentError("“\(entry.name)” isn’t open. Open it in Tablet, then try again.")
        }
    }
    #endif

    /// Shows a database, and a table in it if `table` isn't `nil`. On the Mac, this opens the
    /// database if it isn't open.
    func show(_ entry: DatabaseLibrary.Entry, table: String?) async throws {
        if let session = session(showing: entry.url) {
            if let table { try show(table, in: session) }
            bringForward(session)
            return
        }
        #if os(macOS)
        let url: URL
        do {
            (url, _) = try DatabaseLibrary.resolve(entry.bookmark)
        } catch {
            throw IntentError.notFound(entry.name)
        }
        let key = DatabaseLibrary.key(for: url)
        if !accessed.contains(key), url.startAccessingSecurityScopedResource() {
            accessed.insert(key)
        }
        if let table {
            pending[key] = (table, .now + .seconds(30))
        }
        do {
            if let openDocument = TabOpener.shared.openDocument {
                try await openDocument(at: url)
            } else {
                _ = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
            }
        } catch {
            pending[key] = nil
            throw IntentError("\(error.localizedDescription)")
        }
        NSApp.activate()
        #else
        try checkCanShow(entry)
        #endif
    }

    private func show(_ table: String, in session: DatabaseSession) throws {
        guard let summary = session.summary(named: table) else {
            throw IntentError("“\(session.database.url.lastPathComponent)” no longer has a table named “\(table)”.")
        }
        session.showsCommandPalette = false
        session.detailMode = .data
        session.show(summary.id) { description in (QuerySpec(table: description.ref), nil) }
    }

    private func bringForward(_ session: DatabaseSession) {
        #if os(macOS)
        MCPRegistry.shared.window(showing: session)?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        #endif
    }
}
