import Foundation

/// SQLite's sidecar files: the write-ahead log, its shared-memory index, and the rollback journal.
public enum SidecarKind: String, CaseIterable, Sendable, Hashable {
    case wal = "-wal"
    case shm = "-shm"
    case journal = "-journal"

    /// The sidecar URL for a database: SQLite appends the suffix to the full file name
    /// (`app.db` → `app.db-wal`).
    public func url(forDatabaseAt databaseURL: URL) -> URL {
        databaseURL.deletingLastPathComponent()
            .appending(path: databaseURL.lastPathComponent + rawValue, directoryHint: .notDirectory)
    }
}

/// What the current process can observe about a sidecar file.
public struct SidecarStatus: Sendable, Hashable {
    public var kind: SidecarKind
    public var url: URL
    public var exists: Bool
    public var isReadable: Bool
    public var isWritable: Bool

    public static func inspect(_ kind: SidecarKind, databaseURL: URL) -> SidecarStatus {
        let url = kind.url(forDatabaseAt: databaseURL)
        let path = url.path(percentEncoded: false)
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: path)
        // access(2) reflects sandbox extensions, unlike checking POSIX permissions.
        return SidecarStatus(
            kind: kind,
            url: url,
            exists: exists,
            isReadable: exists && access(path, R_OK) == 0,
            isWritable: exists && access(path, W_OK) == 0
        )
    }

    public static func inspectAll(databaseURL: URL) -> [SidecarStatus] {
        SidecarKind.allCases.map { inspect($0, databaseURL: databaseURL) }
    }
}

/// Grants a sandboxed process access to a database's sidecar files.
///
/// The App Sandbox only extends access to the file the user picked. SQLite also needs the
/// `-wal`, `-shm` and `-journal` files next to it. macOS treats those as *related items*
/// when the app's Info.plist declares their extensions in a `CFBundleDocumentTypes` entry
/// with `NSIsRelatedItemType`, and a registered `NSFilePresenter` names the database as its
/// `primaryPresentedItemURL`. A coordinated access on the related URL then issues the
/// sandbox extension. Outside the sandbox this is harmless.
///
/// iOS and visionOS have no related items: there, coordinating grants nothing, and the app needs
/// access to the database's folder instead.
///
/// Grant access *before* opening the database: SQLite opens the WAL sidecars on the first read.
public final class RelatedItemAccess: Sendable {
    public struct Grant: Sendable, Hashable {
        public var kind: SidecarKind
        public var succeeded: Bool
        public var error: String?
    }

    public let databaseURL: URL
    private let presenters: [SidecarPresenter]

    public init(databaseURL: URL, kinds: [SidecarKind] = SidecarKind.allCases) {
        self.databaseURL = databaseURL
        self.presenters = kinds.map { SidecarPresenter(primary: databaseURL, kind: $0) }
        for presenter in presenters {
            NSFileCoordinator.addFilePresenter(presenter)
        }
    }

    deinit {
        for presenter in presenters {
            NSFileCoordinator.removeFilePresenter(presenter)
        }
    }

    /// Coordinates an access to every sidecar so the sandbox extends access to it.
    ///
    /// - Parameter writing: Request write access. SQLite needs it to create a missing `-shm`
    ///   or `-wal`, and to use the WAL index of a database another process is writing.
    @discardableResult
    public func requestAccess(writing: Bool) -> [Grant] {
        presenters.map { presenter in
            let coordinator = NSFileCoordinator(filePresenter: presenter)
            let url = presenter.kind.url(forDatabaseAt: databaseURL)
            var coordinationError: NSError?
            var succeeded = false
            if writing {
                coordinator.coordinate(writingItemAt: url, options: [], error: &coordinationError) { _ in
                    succeeded = true
                }
            } else {
                coordinator.coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { _ in
                    succeeded = true
                }
            }
            return Grant(kind: presenter.kind, succeeded: succeeded, error: coordinationError?.localizedDescription)
        }
    }
}

final class SidecarPresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    // Immutable after init; NSFilePresenter requires an NSObject subclass.
    let kind: SidecarKind
    #if os(macOS)
    let primaryPresentedItemURL: URL?
    #endif
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue

    init(primary: URL, kind: SidecarKind) {
        self.kind = kind
        #if os(macOS)
        self.primaryPresentedItemURL = primary
        #endif
        self.presentedItemURL = kind.url(forDatabaseAt: primary)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "SQLiteCore.SidecarPresenter\(kind.rawValue)"
        self.presentedItemOperationQueue = queue
    }
}
