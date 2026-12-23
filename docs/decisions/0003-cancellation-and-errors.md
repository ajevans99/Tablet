# 0003: Cancellation and errors in SQLiteCore

**Status:** accepted, Phase 1 (December 2026)

## Context

In the spike, cancelling a task threw `CancellationError` (GRDB's behavior), while
`SQLiteDatabase.interrupt()` threw GRDB's `DatabaseError` with `SQLITE_INTERRUPT`. Every other
failure was a raw `DatabaseError`, whose description includes the SQL statement. The app imported
GRDB to recognize interrupts, and string-matched `"SQLite error 23"` to explain sandbox failures.

## Decision

### Cancellation

- **Cancel the Swift task.** Cancelling a task that awaits any `SQLiteCore` read interrupts the
  running statement (`sqlite3_interrupt`) and the call throws `CancellationError`. A query that
  never ends on its own stops in well under a second (`cancellingTheTaskInterruptsARunningQuery`).
- **`interrupt()`** stops whatever is running on that connection, whoever started it, and also
  surfaces as `CancellationError`. Use it to stop work you don't own, such as when a window closes.
- **Streams:** `scanAnchors` stops when its consumer stops iterating or its task is cancelled.
- `TableBrowser.loadPage` checks for cancellation after fetching, so a cancelled page is never
  recorded.
- A connection runs one statement at a time, in the order they're made. Long scans run on a
  connection of their own (anchor scans open one; see
  [0016](0016-connections-and-background-work.md)) so they never delay paging, and cancelling them
  leaves paging alone.
- Callers treat `CancellationError` as "nothing to report", never as a failure to show.

### Errors

Every throwing API throws either `CancellationError` or a `SQLiteCoreError`.
`SQLiteCoreError.normalize(_:)` translates GRDB's errors at the package boundary:

| Case | Raised for | Typical cause | Suggested handling |
|---|---|---|---|
| `notADatabase` | Header check, `SQLITE_NOTADB` | Not SQLite, encrypted, or a zero-byte file | "Not a SQLite database" |
| `cannotRead(url:underlying:)` | Reading the header | Missing file, no permission | Show the reason |
| `cannotOpen(message:)` | `SQLITE_CANTOPEN` | WAL database with no `-wal`/`-shm` on disk, which a read-only connection can't create | Fall back to `immutable` with a staleness warning |
| `accessDenied(message:)` | `SQLITE_AUTH`, `SQLITE_PERM` | The sandbox refused a `-wal`/`-shm` sidecar (error 23, seen in the spike; needs the sandbox, so not unit-tested) | Same fallback; explain sidecar access |
| `busy(message:)` | `SQLITE_BUSY`, `SQLITE_LOCKED` | Another process holds a lock past the 1 s busy timeout | Offer to retry |
| `corrupt(message:)` | `SQLITE_CORRUPT` | A damaged page | Show the rows already loaded and mark the table damaged |
| `unknownTable(_:)` | Describing a table | The table disappeared | Refresh the schema |
| `unknownColumn(_:)` | Resolving a `QuerySpec` | A saved spec names a column that's gone | Drop the filter or sort, and say so |
| `missingModule(_:)` | SQLite's "no such module: X" | A virtual table from an extension macOS's SQLite lacks, such as `vec0` | Show the table's structure and name the module |
| `cannotWrite(url:underlying:)` | Exporting rows to a file | The disk is full, or the folder is gone or read-only | Show the reason; the partial file is already removed |
| `sqlite(code:message:)` | Anything else | `no such table: main.gone` in a broken view | Show SQLite's message on that table only |

- **Failures are per operation.** One bad table, view or page doesn't poison the connection or
  the database. The corpus tests check this for a broken view, a missing module and a corrupt
  page, and that every relation in the corpus either browses or fails with a `SQLiteCoreError`.
- **Messages are SQLite's message without the SQL**, so they're fit to show.
- Corruption is reported when a damaged page is reached, not when the file opens: rows before the
  damage still load. Opening doesn't run `PRAGMA quick_check`, which costs O(file size).
- A zero-byte file is reported as `notADatabase`. SQLite would treat it as an empty database,
  but there's nothing to browse and it's usually a failed copy.

## Changes made

- Added `SQLiteCoreError.swift` with the classified cases and `normalize(_:)`. `SQLiteDatabase`
  routes its connection setup, every read and the anchor-scan stream through it.
- `interrupt()` now surfaces as `CancellationError`; the existing cancellation test asserts both
  paths.
- The app matches `SQLiteCoreError.accessDenied` instead of the string `"SQLite error 23"`, and
  `GridModel` no longer imports GRDB to detect `SQLITE_INTERRUPT`.

## Not changed

- The SwiftUI document reader still returns failures as a value (`DatabaseOpenResult.failed`),
  because macOS 27.3 drops errors thrown from `DocumentReader.read` (spike finding).
- Previews of TEXT containing a NUL byte end at the NUL without being marked truncated, because
  SQLite's `substr` and `length` stop there; `fetchValue` returns the whole value. This is pinned
  by `textAndBlobEdgeCasesKeepTheirStorageClass` and left for the cell-detail work.
