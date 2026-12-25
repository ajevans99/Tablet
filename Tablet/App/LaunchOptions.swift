import Foundation
import SQLiteCore

/// Switches read from launch arguments (`-TabletOpenMode immutable`) or user defaults.
/// Used by the performance harness and the sandbox experiments; all default to normal behavior.
nonisolated enum LaunchOptions {
    private static var defaults: UserDefaults { .standard }

    /// `-TabletOpenMode readOnly|immutable`
    static var openMode: OpenMode {
        defaults.string(forKey: "TabletOpenMode").flatMap(OpenMode.init(rawValue:)) ?? .readOnly
    }

    /// `-TabletSidecarAccess NO` skips the related-item file presenters (sandbox experiment).
    static var requestsSidecarAccess: Bool { flag("TabletSidecarAccess", default: true) }

    /// `-TabletFallbackToImmutable NO` reports WAL open failures instead of falling back.
    static var fallsBackToImmutable: Bool { flag("TabletFallbackToImmutable", default: true) }

    /// `-TabletDenySidecars YES` acts as if the sandbox blocked the -wal and -shm files of a
    /// database outside a granted folder, as on an iPhone or iPad, where the Simulator allows them.
    static var deniesSidecars: Bool { flag("TabletDenySidecars", default: false) }

    /// `-TabletSelectTable name` selects a table when a document opens.
    static var initialTable: String? { defaults.string(forKey: "TabletSelectTable") }

    /// `-TabletOpenSample YES` opens the sample database at launch on iPhone, iPad and Apple Vision
    /// Pro, for screenshots.
    static var opensSample: Bool { flag("TabletOpenSample", default: false) }

    /// `-TabletShow structure|diagram|inspector` opens that part of the window with the database,
    /// for screenshots.
    static var initialPane: String? { defaults.string(forKey: "TabletShow") }

    /// `-TabletFocus "row column"` focuses a cell of the first table shown, for screenshots.
    static var initialFocus: (row: Int, column: String)? {
        guard let parts = defaults.string(forKey: "TabletFocus")?.split(separator: " ", maxSplits: 1), parts.count == 2,
            let row = Int(parts[0]), row > 0
        else { return nil }
        return (row - 1, String(parts[1]))
    }

    /// `-TabletQuery "SQL"` runs a query and shows its rows, for screenshots.
    static var initialQuery: String? { defaults.string(forKey: "TabletQuery") }

    /// `-TabletQueryName "name"` names the `-TabletQuery` query, for screenshots.
    static var initialQueryName: String? { defaults.string(forKey: "TabletQueryName") }

    /// `-TabletDescribe "words"` has Apple Intelligence write a query, for screenshots.
    static var initialDescription: String? { defaults.string(forKey: "TabletDescribe") }

    /// `-TabletDescribeChange "words"` types a change to the `-TabletQuery` query without sending
    /// it, for screenshots.
    static var initialChange: String? { defaults.string(forKey: "TabletDescribeChange") }

    /// `-TabletSort "column [desc]"` sorts the first table shown (performance harness).
    static var initialSort: SortSpec? {
        guard let text = defaults.string(forKey: "TabletSort"), !text.isEmpty else { return nil }
        let parts = text.split(separator: " ")
        let descending = parts.count > 1 && parts.last?.lowercased() == "desc"
        let column = (descending ? parts.dropLast() : parts[...]).joined(separator: " ")
        return SortSpec(column: column, ascending: !descending)
    }

    /// `-TabletFilter text` filters the first table shown, as if typed in the filter field.
    static var initialFilter: String? { defaults.string(forKey: "TabletFilter") }

    /// `-TabletScrollBenchmark seconds` scrolls the grid after the first rows appear.
    static var scrollBenchmarkSeconds: Double? {
        let value = defaults.double(forKey: "TabletScrollBenchmark")
        return value > 0 ? value : nil
    }

    /// `-TabletScrollSpeed points-per-second` for the scroll benchmark (default 6000).
    static var scrollSpeed: Double {
        let value = defaults.double(forKey: "TabletScrollSpeed")
        return value > 0 ? value : 6_000
    }

    /// `-TabletScrollBenchmarkDelay seconds` waits before scrolling (default 0.75), e.g. to let
    /// Instruments attach first.
    static var scrollBenchmarkDelay: Double {
        defaults.object(forKey: "TabletScrollBenchmarkDelay") == nil ? 0.75 : defaults.double(forKey: "TabletScrollBenchmarkDelay")
    }

    /// `-TabletScrollJumpInterval seconds` also jumps to a random row this often during the scroll
    /// benchmark, like dragging the scroller thumb, so random-access paging is measured too.
    static var scrollJumpInterval: Double? {
        let value = defaults.double(forKey: "TabletScrollJumpInterval")
        return value > 0 ? value : nil
    }

    /// `-TabletQuitWhenDone YES` terminates after the open report or scroll benchmark.
    static var quitsWhenDone: Bool { flag("TabletQuitWhenDone", default: false) }

    /// `-TabletQuiet YES` keeps a harness launch from interrupting whoever is using the Mac: no
    /// Dock icon, menu bar or activation, and windows that are nearly transparent and ignore the
    /// mouse. See ``QuietMode``.
    static var isQuiet: Bool { flag("TabletQuiet", default: false) }

    /// `-TabletQuietAlpha 0.01` sets how opaque quiet windows are.
    static var quietAlpha: CGFloat {
        guard defaults.object(forKey: "TabletQuietAlpha") != nil else { return 0.01 }
        return CGFloat(min(max(defaults.double(forKey: "TabletQuietAlpha"), 0), 1))
    }

    /// Launch arguments arrive as strings ("NO"), which `bool(forKey:)` understands but a
    /// cast to `Bool` does not.
    private static func flag(_ key: String, default value: Bool) -> Bool {
        defaults.object(forKey: key) == nil ? value : defaults.bool(forKey: key)
    }
}
