import Foundation
import SQLiteCore

#if os(macOS)
import AppKit
#endif

/// A comparison window's state: a database open in Tablet ("before") against another file
/// ("after"), such as a copy taken after a migration.
///
/// The schemas are compared first. Then the rows of each table both sides have are compared one
/// table at a time, the selected table first, so the sidebar fills in while the window is open.
/// Closing the window cancels whatever is running and closes the connection.
@MainActor @Observable
final class ComparisonModel {
    enum Item: Hashable {
        case schema
        case table(String)
    }

    enum State {
        case opening
        case ready
        case failed(String)
    }

    enum TableResult {
        case compared(RowComparison)
        case failed(String)
    }

    /// A table on either side, as the sidebar lists it.
    struct TableEntry: Identifiable, Hashable {
        var name: String
        /// The Core Data entity it holds, if the "before" database is a Core Data store.
        var entity: String?
        var object: SchemaComparison.Object
        var id: String { name }

        var isOnBothSides: Bool { object.change == .unchanged || object.change == .changed }
        /// Whether its rows are compared: it's an ordinary table on both sides.
        var comparesRows: Bool { isOnBothSides && !object.isVirtual }
    }

    let id = UUID()
    let beforeURL: URL
    let afterURL: URL
    let beforeMode: OpenMode
    private(set) var afterMode: OpenMode?
    private(set) var state = State.opening
    private(set) var schema: SchemaComparison?
    private(set) var tables: [TableEntry] = []
    private(set) var results: [String: TableResult] = [:]
    /// The table whose rows are being compared.
    private(set) var comparing: String?
    var selection: Item? = .schema

    @ObservationIgnored private let entityTitles: [String: String]
    /// Keeps the "before" database's sidecars open to this process after its window closes.
    @ObservationIgnored private let beforeSidecars: RelatedItemAccess?
    @ObservationIgnored private var afterSidecars: RelatedItemAccess?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var closeObserver: NSObjectProtocol?
    #if !os(macOS)
    @ObservationIgnored private var accessesAfterURL = false
    #endif

    /// Comparisons by window, for the window scene to find its model by ID.
    private static var models: [UUID: ComparisonModel] = [:]

    static func model(for id: UUID) -> ComparisonModel? { models[id] }

    init(session: DatabaseSession, after: URL) {
        beforeURL = session.database.url
        beforeMode = session.openMode
        afterURL = after
        beforeSidecars = session.opened.sidecarAccess
        var titles: [String: String] = [:]
        if let coreData = session.coreData {
            for summary in session.schema.tables {
                if let title = coreData.title(of: summary) { titles[summary.name.lowercased()] = title }
            }
        }
        entityTitles = titles
        #if !os(macOS)
        // A file picked in the document browser is readable only while its scope is open.
        accessesAfterURL = after.startAccessingSecurityScopedResource()
        #endif
        Self.models[id] = self
    }

    var beforeName: String { beforeURL.lastPathComponent }
    var afterName: String { afterURL.lastPathComponent }

    func entry(named name: String) -> TableEntry? { tables.first { $0.name == name } }

    #if os(macOS)
    /// Starts comparing once the window shows, and stops when `window` closes.
    func attach(to window: NSWindow) {
        guard closeObserver == nil else { return }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        start()
    }
    #endif

    /// Starts comparing; does nothing if already started.
    func start() {
        guard task == nil else { return }
        task = Task { await run() }
    }

    /// Stops comparing and lets go of the files.
    func close() {
        task?.cancel()
        task = nil
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        Self.models[id] = nil
        #if !os(macOS)
        if accessesAfterURL { afterURL.stopAccessingSecurityScopedResource() }
        accessesAfterURL = false
        #endif
    }

    private func run() async {
        let clock = ContinuousClock()
        let start = clock.now
        let comparison: DatabaseComparison
        do {
            let opened = try await Self.open(before: beforeURL, beforeMode: beforeMode, after: afterURL)
            comparison = opened.comparison
            afterSidecars = opened.sidecars
            afterMode = comparison.afterMode
            let schema = try await comparison.schema()
            self.schema = schema
            // By the name shown, so a Core Data store's entities come before its Z_ tables.
            tables = schema.objects.filter { $0.type == "table" }
                .map { object in TableEntry(name: object.name, entity: entityTitles[object.name.lowercased()], object: object) }
                .sorted { ($0.entity ?? $0.name).localizedStandardCompare($1.entity ?? $1.name) == .orderedAscending }
            state = .ready
            Analytics.send(.databasesCompared)
            Telemetry.report(
                "COMPARE",
                [
                    "before": beforeName, "after": afterName, "afterMode": comparison.afterMode.rawValue,
                    "schemaChanges": schema.changes.count, "tables": tables.count,
                    "ms": Telemetry.milliseconds(clock.now - start),
                ])
        } catch is CancellationError {
            return
        } catch {
            state = .failed(error.localizedDescription)
            return
        }

        while !Task.isCancelled, let name = nextTable() {
            comparing = name
            let tableStart = clock.now
            do {
                let rows = try await comparison.rows(of: name)
                results[name] = .compared(rows)
                Telemetry.report(
                    "COMPARE_ROWS",
                    [
                        "table": name, "removed": rows.removed, "added": rows.added, "changed": rows.changed,
                        "unmatched": rows.unavailable != nil, "ms": Telemetry.milliseconds(clock.now - tableStart),
                    ])
            } catch is CancellationError {
                break
            } catch {
                results[name] = .failed(error.localizedDescription)
            }
        }
        comparing = nil
    }

    /// The selected table if it's waiting, else the first one waiting.
    private func nextTable() -> String? {
        let waiting = tables.filter { $0.comparesRows && results[$0.name] == nil }.map(\.name)
        if case .table(let name) = selection, waiting.contains(name) { return name }
        return waiting.first
    }

    /// Asks for the "after" file's sidecars, then opens both files: file work kept off the main
    /// thread.
    @concurrent
    private static func open(
        before: URL, beforeMode: OpenMode, after: URL
    ) async throws -> (comparison: DatabaseComparison, sidecars: RelatedItemAccess?) {
        let header = try DatabaseFileHeader(contentsOf: after)
        var sidecars: RelatedItemAccess?
        if header.isWAL || SidecarStatus.inspectAll(databaseURL: after).contains(where: \.exists) {
            let access = RelatedItemAccess(databaseURL: after)
            access.requestAccess(writing: true)
            sidecars = access
        }
        let comparison = try await DatabaseComparison(before: before, beforeMode: beforeMode, after: after)
        return (comparison, sidecars)
    }
}

#if !os(macOS)
extension ComparisonModel: Identifiable {}
#endif
