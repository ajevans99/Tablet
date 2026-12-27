# 0002: The public API of SQLiteCore

**Status:** accepted, Phase 1 (December 2026); the rows surface was extended in
[0004](0004-queryspec-and-snapshot-paging.md) and copying and exporting were added in
[0005](0005-copy-and-export.md)

## Context

`SQLiteCore` is the engine package. Today only the app uses it, but App Intents and extensions
are expected to reuse it, so its public surface should be deliberate. In the spike everything was
`public`, and a few GRDB types leaked through it.

## Decision

The public API is the read-only browsing surface below. Everything else is internal.

| Area | Public API |
|---|---|
| Opening | `SQLiteDatabase` (`init(url:mode:)`, `url`, `mode`, `header`, `makeBackgroundConnection()`, `interrupt()`, `closeAll()`), `OpenMode`, `DatabaseFileHeader`, `RelatedItemAccess`, `SidecarKind`, `SidecarStatus` |
| Metadata | `info()` → `DatabaseInfo`; `schema()` → `DatabaseSchema`, `TableSummary`, `TableRef`; `describe(_:)`, `describeEach(_:)` → `TableDescription`, `ColumnInfo`, `ForeignKeyInfo`, `IndexInfo`, `RowKey`, `Affinity`, `ColumnPresentation`; `structure(of:)` → `TableStructure`, `TriggerInfo` |
| Rows | `QuerySpec`, `Filter`, `BrowseQuery` (`init(_:spec:)`), `SortSpec`, `RowCursor`, `PageStart`, `fetchPage(_:start:limit:)` → `Page` (with `rowKeys`), `RowLocator`, `fetchRow(_:at:)`, `fetchCell(_:column:at:limit:)`, `TableBrowser` (`scan()` → `AnchorBatch`, `apply(_:)` → `ScanProgress`, `LoadedPage`); see [0004](0004-queryspec-and-snapshot-paging.md) |
| Counting | `estimatedRowCount(_:)`, `estimate(_:)`, `exactRowCount(_:)`, `rowidRange(_:)`, `RowCount` |
| SQL text | `SQLScript`, `SQLToken`, `SQLFormatter`, `SQLCompletionCatalog`, `SQLCompletion`, `diagnose(_:catalog:)` → `SQLDiagnostic`; see [0006](0006-sql-queries.md) |
| Copy and export | `fetchValues(_:at:)`, `export(_:as:to:progress:)`, `RowFormat`, `RowWriter` (`init(format:columns:includesHeader:)`, `text(_:)`); see [0005](0005-copy-and-export.md) |
| Values | `Cell`, `StorageClass`, GRDB's `DatabaseValue`, `String.sqlIdentifier`, `RowLabel` (`text(for:columns:excluding:)`) |
| Errors | `SQLiteCoreError`, plus `CancellationError` (see [0003](0003-cancellation-and-errors.md)) |

Rules for that surface:

1. **GRDB is an implementation detail, except `DatabaseValue`.** No public signature mentions
   `Database`, `DatabaseQueue`, `Row`, `StatementArguments` or `DatabaseError`. `DatabaseValue`
   is kept on purpose: it's a `Sendable`, `Hashable` enum over SQLite's five storage classes,
   and wrapping it would copy every cell of every page while scrolling. `SQLiteCore` re-exports
   it with `public import GRDB`.
2. **Read-only.** Nothing public writes to a database. (`export` writes a file of rows, never a
   database.) Editing will be a separate type that writes through GRDB transactions (spike
   finding), with its own decision record.
3. **SQL is built only inside `SQLiteCore`.** Identifiers are quoted with `sqlIdentifier` and
   values are always bound. The app never assembles SQL for browsing.
4. **Concurrency.** Every public type is `Sendable`. Database work is `async` and runs on the
   connection's serial queue. The only synchronous work is opening (header plus connection) and
   inspecting sidecars, both of which are cheap.
5. **Diagnostics aren't contract.** `Page.elapsed`, `LoadedPage.strategy` and the signposts exist
   for telemetry and benchmarks, and may change at any time.

## Changes made

- `PageQuery`, `BrowseQuery.page(_:limit:)` and `BrowseQuery.cursorScan()` are now internal. They
  exposed `StatementArguments` and raw SQL, and the app never used them; tests reach them with
  `@testable import`.
- The app no longer imports GRDB to inspect errors (see 0003). It still imports GRDB where it
  names or switches over `DatabaseValue` (cell formatting, row keys, the inspector), as rule 1
  allows.

- Phase 2 replaced `fetchValue(_:column:at:)` with row-level access for the inspector.
  `Page.rowKeys` (and `LoadedPage.rowKeys`) carry each row's key (rowid or primary key; empty
  for relations without one), so the app can find a row again without keeping its cells.
  `RowLocator` is either that key or, for views, a position in the query's deterministic order.
  `fetchRow(_:at:)` returns one row previewed like a page; `fetchCell(_:column:at:limit:)`
  returns one value in full or cut to `limit` characters or bytes, with its full `length`. A row
  found by key is returned even if it no longer matches the filters, so the inspector keeps
  showing it. `ColumnPresentation.json` marks columns declared `JSON`.
- Phase 2 added `structure(of:)`, which reads a table's `CREATE` statement and triggers even
  when SQLite can't describe the table (it reports why in `TableStructure.unavailable` instead
  of throwing), and `IndexInfo.sql`.
- Phase 2 added copying and exporting ([0005](0005-copy-and-export.md)): `fetchValues(_:at:)`
  reads whole rows for the clipboard, `export(_:as:to:progress:)` streams a query to a CSV, TSV
  or JSON file, `RowWriter` formats both, and `SQLiteCoreError.cannotWrite` reports file errors.

## Stability policy

Until 1.0, `SQLiteCore` is versioned with the app and has no semantic version of its own. A pull
request that changes the surface above updates this note and the app in the same change. Before
the first App Intent or extension that depends on `SQLiteCore` ships, add
`swift package diagnose-api-breaking-changes <last release tag>` to CI so the surface can't drift
unnoticed.
