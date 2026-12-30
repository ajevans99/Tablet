import Foundation
import Observation
import SQLiteCore
import SwiftUI
import UniformTypeIdentifiers

/// A database opened for browsing.
///
/// Tablet adopts the SwiftUI document API as a *viewer*: `ReadableDocument` with
/// `DocumentGroup(viewer:makeReadableDocument:)`. SwiftUI owns the open panel, Open Recent,
/// window restoration and coordinated access to the file. The reader never loads the file
/// into memory: it reads the 100-byte header and opens a read-only SQLite connection on the
/// URL, which is why opening a 10 GB database costs the same as opening a 10 KB one.
@Observable
nonisolated final class DatabaseDocument: ReadableDocument {
    static var readableContentTypes: [UTType] { [.sqliteDatabase, .database, .data] }

    @MainActor private(set) var session: DatabaseSession?
    @MainActor private(set) var openFailure: OpenFailure?
    @MainActor let configuration: URLDocumentConfiguration
    let createdAt = ContinuousClock.now

    @MainActor init(configuration: URLDocumentConfiguration) {
        self.configuration = configuration
    }

    func reader(configuration: sending ReadConfiguration) -> sending DatabaseFileReader {
        .forWindow
    }

    @MainActor
    func apply(snapshot: sending DatabaseOpenResult, previous: sending DatabaseOpenResult?) async throws {
        switch snapshot {
        case .opened(let opened):
            // `previous` is non-nil when SwiftUI re-reads the file after another process changed
            // or replaced it. The window keeps its queries, table, sort, filter and scroll
            // position, and reads through the new connection.
            if previous == nil, let session, session.database.url == opened.database.url {
                // On iPhone and iPad, SwiftUI reads a document a second time as its window
                // finishes opening. Keep the session that's already showing, unless the new read
                // got the write-ahead log the first one couldn't.
                if session.opened.fallbackReason != nil, opened.fallbackReason == nil {
                    session.reopen(opened)
                }
                return
            }
            if previous != nil, let session {
                session.reopen(opened)
            } else {
                session?.close()
                let session = DatabaseSession(opened: opened, documentCreatedAt: createdAt)
                self.session = session
                session.recordInLibrary()
                Analytics.send(
                    .databaseOpened(
                        isCoreData: opened.coreData != nil, isSnapshot: session.openMode == .immutable,
                        isSample: opened.database.url.lastPathComponent == SampleDatabase.fileName))
            }
            openFailure = nil
            Telemetry.report(
                "APPLIED",
                [
                    "file": opened.database.url.lastPathComponent,
                    "isReload": previous != nil,
                    "sinceDocumentCreatedMs": Telemetry.milliseconds(ContinuousClock.now - createdAt),
                ])
        case .failed(let failure):
            openFailure = failure
            Analytics.send(.databaseOpenFailed(failure.reason))
        }
    }
}

/// What the reader hands the document. The reader never throws: on macOS 27.3 an error thrown
/// from `DocumentReader.read` is not presented and leaves the window empty, so failures are
/// delivered as a value and shown in the window.
nonisolated enum DatabaseOpenResult: Sendable {
    case opened(OpenedDatabase)
    case failed(OpenFailure)
}

nonisolated struct OpenFailure: Sendable, Hashable {
    /// The kind of failure, for usage data.
    enum Reason: String {
        case notADatabase, accessDenied, corrupt, busy, cannotOpen, other
    }

    var title: String
    var message: String
    var detail: String
    var reason: Reason

    init(_ error: any Error, url: URL) {
        reason =
            switch error as? SQLiteCoreError {
            case .notADatabase: .notADatabase
            case .accessDenied: .accessDenied
            case .corrupt: .corrupt
            case .busy: .busy
            case .cannotOpen, .cannotRead: .cannotOpen
            default: .other
            }
        detail = String(describing: error)
        switch error as? SQLiteCoreError {
        case .notADatabase:
            title = String(localized: "Not a SQLite Database")
            message = String(localized: "“\(url.lastPathComponent)” doesn’t start with a SQLite file header.")
        case .accessDenied:
            title = String(localized: "Couldn’t Read the Write-Ahead Log")
            message = String(
                localized: "Tablet doesn’t have permission to read the files next to “\(url.lastPathComponent)” that hold its recent changes (-wal and -shm).")
        default:
            title = String(localized: "Couldn’t Open “\(url.lastPathComponent)”")
            message = DisplayError.text(error)
        }
    }
}

/// The snapshot handed from the background reader to the document: an open connection plus
/// everything learned while opening it.
nonisolated struct OpenedDatabase: Sendable {
    struct Step: Sendable, Hashable {
        var name: String
        var milliseconds: Double
    }

    var database: SQLiteDatabase
    var schema: DatabaseSchema
    /// How a Core Data or SwiftData store's tables map onto its model; `nil` for other databases.
    var coreData: CoreDataStore?
    var info: DatabaseInfo
    var requestedMode: OpenMode
    /// Why the database was opened `immutable` instead of the requested mode.
    var fallbackReason: String?
    /// Whether a non-empty `-wal` file existed when opening. Immutable mode ignores it, so
    /// only then can the immutable view be missing committed changes.
    var hadWALContent: Bool
    var sidecarAccess: RelatedItemAccess?
    var sidecarGrants: [RelatedItemAccess.Grant]
    var sidecarsBeforeOpen: [SidecarStatus]
    var sidecarsAfterOpen: [SidecarStatus]
    var steps: [Step]
    /// The table shown first, with its first page already fetched and formatted, so the
    /// window's first frame has rows in it.
    var initialTable: PreparedTable?
}

nonisolated struct DatabaseFileReader: DocumentReader {
    var mode: OpenMode
    var requestsSidecarAccess: Bool
    var fallsBackToImmutable: Bool
    /// Whether to fetch the first page of the table a window shows first. Actions in Shortcuts
    /// don't show one.
    var preparesFirstTable = true

    /// Opens a database to show in a window.
    static var forWindow: DatabaseFileReader {
        DatabaseFileReader(
            mode: LaunchOptions.openMode,
            requestsSidecarAccess: LaunchOptions.requestsSidecarAccess,
            fallsBackToImmutable: LaunchOptions.fallsBackToImmutable
        )
    }

    @concurrent
    func read(from source: URL, progress: consuming Subprogress) async throws -> sending DatabaseOpenResult {
        await result(from: source, reporter: progress.start(totalCount: 5))
    }

    /// Opens the database again outside SwiftUI's document reading, for example after someone
    /// grants access to its folder.
    @concurrent
    func read(from source: URL) async -> sending DatabaseOpenResult {
        await result(from: source, reporter: nil)
    }

    private func result(from source: URL, reporter: ProgressManager?) async -> DatabaseOpenResult {
        do {
            return .opened(try await open(source, reporter: reporter))
        } catch {
            Telemetry.report("OPEN_FAILED", ["file": source.lastPathComponent, "error": String(describing: error)])
            return .failed(OpenFailure(error, url: source))
        }
    }

    private func open(_ source: URL, reporter: ProgressManager?) async throws -> OpenedDatabase {
        let clock = ContinuousClock()
        var last = clock.now
        var steps: [OpenedDatabase.Step] = []
        func mark(_ name: String) {
            let now = clock.now
            steps.append(.init(name: name, milliseconds: Telemetry.milliseconds(now - last)))
            last = now
        }

        #if !os(macOS)
        // Access to a granted folder covers the -wal and -shm files beside the database.
        let folderGranted = FolderAccess.shared.covers(source)
        #else
        let folderGranted = false
        #endif
        let header = try DatabaseFileHeader(contentsOf: source)
        mark("header")
        let before = SidecarStatus.inspectAll(databaseURL: source)

        var access: RelatedItemAccess?
        var grants: [RelatedItemAccess.Grant] = []
        // Rollback-journal databases only touch a sidecar when a hot journal exists.
        let needsSidecars = header.isWAL || before.contains { $0.exists }
        if requestsSidecarAccess, needsSidecars {
            let related = RelatedItemAccess(databaseURL: source)
            grants = related.requestAccess(writing: true)
            access = related
            mark("sidecarAccess")
        }
        reporter?.complete(count: 1)

        var openedMode = mode
        var fallbackReason: String?
        let database: SQLiteDatabase
        do {
            if LaunchOptions.deniesSidecars, header.isWAL, !folderGranted {
                throw SQLiteCoreError.accessDenied(message: "Simulated sandbox denial (-TabletDenySidecars)")
            }
            database = try SQLiteDatabase(url: source, mode: mode)
        } catch let error where mode == .readOnly && header.isWAL && fallsBackToImmutable {
            // Typically the sandbox denied a -wal/-shm sidecar. Immutable mode needs no
            // sidecars but ignores WAL content, so the UI warns that data may be stale.
            fallbackReason = String(describing: error)
            openedMode = .immutable
            database = try SQLiteDatabase(url: source, mode: .immutable)
        }
        mark("connect")
        reporter?.complete(count: 1)

        let schema = try await database.schema()
        let coreData = try? await database.coreDataStore()
        mark("schema")
        reporter?.complete(count: 1)
        let info = try await database.info()
        mark("info")
        reporter?.complete(count: 1)

        let initialName = LaunchOptions.initialTable
        let initialSummary = schema.all.first { $0.name == initialName } ?? schema.firstShown(coreData: coreData)
        var initialTable: PreparedTable?
        if preparesFirstTable, let initialSummary {
            initialTable = try? await PreparedTable.prepare(initialSummary, database: database)
        }
        mark("firstPage")
        reporter?.complete(count: 1)

        let after = SidecarStatus.inspectAll(databaseURL: source)
        Telemetry.report(
            "OPEN",
            [
                "file": source.lastPathComponent,
                "requestedMode": mode.rawValue,
                "openedMode": openedMode.rawValue,
                "fallbackReason": fallbackReason ?? NSNull(),
                "isWAL": header.isWAL,
                "hadWALContent": Self.walHasContent(source),
                "journalMode": info.journalMode,
                "fileSize": info.fileSize ?? -1,
                "tables": schema.tables.count,
                "sidecarAccessRequested": requestsSidecarAccess && needsSidecars,
                "folderGranted": folderGranted,
                "grants": grants.map { "\($0.kind.rawValue):\($0.succeeded ? "ok" : "failed \($0.error ?? "")")" }.joined(separator: " "),
                "sidecarsBefore": before.map(Self.describe).joined(separator: " "),
                "sidecarsAfter": after.map(Self.describe).joined(separator: " "),
                "stepsMs": Dictionary(uniqueKeysWithValues: steps.map { ($0.name, $0.milliseconds) }),
                "initialTable": initialTable?.description.ref.name ?? "",
                "initialTableRows": initialTable?.firstPage.rowCount.value ?? -1,
            ])

        return OpenedDatabase(
            database: database,
            schema: schema,
            coreData: coreData,
            info: info,
            requestedMode: mode,
            fallbackReason: fallbackReason,
            hadWALContent: Self.walHasContent(source),
            sidecarAccess: access,
            sidecarGrants: grants,
            sidecarsBeforeOpen: before,
            sidecarsAfterOpen: after,
            steps: steps,
            initialTable: initialTable
        )
    }

    private static func walHasContent(_ database: URL) -> Bool {
        let path = database.path(percentEncoded: false) + SidecarKind.wal.rawValue
        guard FileManager.default.fileExists(atPath: path) else { return false }
        // If the sandbox hides the size, assume the log has content.
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? nil
        return size.map { $0 > 0 } ?? true
    }

    /// `-wal:erw` = exists, readable, writable; `-` marks what is missing.
    private static func describe(_ status: SidecarStatus) -> String {
        let flags = (status.exists ? "e" : "-") + (status.isReadable ? "r" : "-") + (status.isWritable ? "w" : "-")
        return "\(status.kind.rawValue):\(flags)"
    }
}
