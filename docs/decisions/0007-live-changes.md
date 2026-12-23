# 0007: Showing changes other apps make

**Status:** accepted (December 2026)

## Context

Tablet is often open on a database another process is writing to: an app under development, a
simulator, a test run. Tablet opens files read-only, so it never changes them itself. It must
notice when someone else does, and show the new rows without losing the person's place.

SwiftUI's `DocumentGroup` reads a document again when its file changes on disk. That catches a
rollback-journal commit, which writes the main file, but not a WAL commit, which only appends to
`-wal` until a checkpoint. Before this change, every re-read also rebuilt the window's session,
so the selected query, sort, filter and scroll position were lost.

## Decision

### Poll SQLite's counters on a separate connection

`SQLiteDatabase.version()` returns a `DatabaseVersion` with `PRAGMA data_version` and
`PRAGMA schema_version`. `data_version` changes when any other connection, in this process or
another, commits; `schema_version` changes when the schema does. Both work for rollback journals
and WAL, and both cost a page-1 read (plus the shared-memory index in WAL mode).

Each window's session polls `version()` once a second on its own background connection, so the
poll never waits behind a long sort or scan. A difference from the last reading means another
process committed. What changed (file details, the schema, the selected table's columns) is read
on that connection too, so a refresh never waits behind a page being read. One refresh runs at a
time; changes seen meanwhile are merged into one more refresh after it, so a schema change is
never lost and a slow refresh can't be starved by frequent commits. File-system events weren't used: the sandbox grants access to the database's
`-wal` and `-shm` files only through related-item presenters, and a write to `-wal` doesn't mean
a commit.

Databases opened as `immutable` (the fallback when a WAL file can't be opened) aren't watched:
SQLite assumes they don't change, and `data_version` never does.

### Reload in place, keeping the person's place

- **Rows:** `GridModel` keeps the pages covering the visible rows on screen, marks them
  outdated, starts a new `TableBrowser` with the same spec, and loads those pages again. The
  rows on screen are swapped as they arrive; sort, filter, selection, focus and scroll position
  stay. If a rowid snapshot is still being built, the reload waits until it finishes.
- **Schema:** the sidebar's tables are read again. If the selected table's columns changed, it's
  prepared again with its sort, filter and focus where they still fit. If it was dropped,
  another table is selected.
- **Queries:** the query on screen re-runs its statement when the schema changed, and otherwise
  reloads its pages in place. Other queries, and the table behind a query, reload when shown
  again, so nothing out of sight scans in the background.
- **Counts:** the sidebar's row counts become estimates again (an exact count is out of date),
  except for the table on screen, which counts itself again. The status bar and the inspector's
  database details are read again.

The status bar shows "Updated" for 3 seconds after a refresh.

### A document re-read reuses the session

When `DocumentGroup` reads the file again, `DatabaseSession.reopen` switches the grids to the new
connection in place instead of making a new session. Work still running on the old connection (a
refresh, a table being prepared, a query) starts again on the new one.

### It can be turned off

Settings > "Show changes other apps make" (`RefreshesOnChange`, on by default) stops the poll.
While it's off, a document re-read still adopts the new connection, but the rows on screen only
change if the schema changed under them. Rows loaded later by scrolling come from the current
file either way.

## Consequences

- A commit appears within about a second, in both journal modes.
- Each open window holds one extra connection and reads page 1 once a second.
- A rollback-journal commit can be seen twice, by the poll and by the document re-read. The
  second reload finds the same data and changes nothing on screen.
- Only the pages on screen are read again right away. Other loaded pages are dropped and read
  again when scrolled to.

## Revisit when

- Writes are frequent enough that reloading every second is distracting: coalesce, or offer a
  "new rows" banner instead of reloading.
- Editing arrives: Tablet's own commits will change `data_version` on the poll's connection and
  must not count as someone else's.
