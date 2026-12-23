# 0016: Connections and background work

**Status:** accepted (December 2026)

## Context

GRDB runs a connection's reads one after another, in the order they're made, on one serial queue.
A read waits for everything ahead of it, and a task's priority can't move it up. A review of
the app's concurrency found two places where that ordering, or actor reentrancy, caused
problems. Both were measured with a throwaway test before anything changed:

- **Every anchor scan shared one background connection** with the command palette's column search
  and the SQL editor's completions. A describe issued during a 260 ms scan waited 225 ms, against
  0.1 ms on its own connection. On a cold 10 GB table the scan takes about 38 s, so ⌘K's column
  search could wait that long.
- **`TableBrowser.loadPage` could return a misplaced page.** It plans a page, awaits the read,
  then records the page's bounds. If the scan finished during the await, the scan found no
  approximate bounds to mark stale and left `generation` unchanged. The page then arrived
  approximate, so the grid never fetched it again. In the test, page 30 should have started at row 7,681
  and started at 5,001, with "≈" row numbers, until it scrolled out of the cache.

## Decision

- **A scan opens its own connection.** `SQLiteDatabase.scanAnchors` opens a connection when the
  scan starts, and closes it when the scan ends or is cancelled. `TableBrowser.scan(on:)` became
  `scan()`, so no caller can share a scan's connection by mistake. The session's
  `backgroundDatabase` now serves only metadata: palette columns and completions. Grids no longer
  take a background connection. Afterward, describing 500 tables during a 277 ms scan took 19 ms,
  and 1M-row scans in the app took as long as before (about 81 ms warm).
- **A page fetched while the scan finished is read again.** `loadPage` notes whether the scan was
  complete before its read. If the page came back approximate and the scan finished during the
  read, it plans the page again from the anchors and reads it once more. A browser's scan
  finishes once, so this happens at most once per page.
  `pageInFlightWhenTheScanFinishesIsPlacedExactly` fails without it.
- **`apply(_:)` returns `ScanProgress`**: the row count, generation and whether the snapshot is
  complete, read in the step that applied the batch. The grid used to read each with a separate
  `await`, and other work could run between them.
- **Descriptions are cached by schema version.** `SchemaCache` replaces `CoreDataCache`. It holds
  the Core Data model and table descriptions for `PRAGMA main.schema_version`, shared by all of a
  database's connections. Sidebar row counts, the palette and completions each describe every
  table, and after another app writes, the row counts describe them again. Each table is now
  described once until the schema changes. Tables outside `main`, and queries, aren't cached.
  `describeEach(_:)` describes a list of tables in one read and leaves out those SQLite can't
  describe. Describing 500 tables again from the cache took 0.5 ms.
- **`estimate(_:)`** returns the row-count estimate and the rowid range from one read. Preparing
  a grid needs both, and used to find the range twice.
- **The session's tasks live in `TaskSlots`.** Each kind of work has a slot. Assigning a task
  cancels the one it replaces, and closing the window cancels them all. `close()` used to cancel
  eight tasks by name and missed the palette's. Following a foreign key and showing referring rows
  share one slot, so a second jump replaces a first that's still reading its row, rather than
  both navigating.
- **Smaller changes.**
  - Copying converts rows to text in an `@concurrent` function rather than `Task.detached`, so
    it inherits the copy's priority.
  - An export reports progress through an `AsyncStream` that keeps only the newest count. It used
    to start a main-actor task for each update.
  - `InspectedValue` is checked `Sendable`, and `LineCache` is main-actor isolated.
  - `TextLine` and `RowNumberGlyphs` stay `@unchecked Sendable`, because `CTLine` and `CTFont`
    aren't marked `Sendable`. Both are immutable.

These update the table in [0002](0002-sqlitecore-public-api.md):

- Added: `SQLiteDatabase.describeEach(_:)`, `SQLiteDatabase.estimate(_:)` and
  `TableBrowser.ScanProgress`.
- Changed: `TableBrowser.scan(on:)` became `scan()`, and `TableBrowser.apply(_:)` returns
  `ScanProgress` instead of `RowCount`.

## Considered and rejected

- **Running `TableBrowser` on GRDB's serial queue** with a custom executor, which would remove the
  reentrancy. GRDB reads synchronously on that queue in places, which risks deadlocks.
- **Task priorities** to let interactive reads overtake scans. GRDB's queue is first in, first
  out, so only a separate connection lets a read skip ahead.
- **Moving the launch row-count pass off the main connection.** Measured during the pass over
  500 tables, page reads took 0.3 ms at the median and 1.4 ms at worst, against 1.0 ms at worst
  with no pass running.

## Consequences

- A table grid's scan and a query grid's scan now run side by side rather than one after the
  other, and each holds a file descriptor and a page cache while it runs.
- The describe cache keeps every table described so far until the schema changes.
- Revisit a connection pool if more kinds of work need their own connections, such as MCP tool
  calls, which still open one for each call.
