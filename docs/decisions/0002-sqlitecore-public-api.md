# 0002: The public API of SQLiteCore

**Status:** accepted, Phase 1 (December 2026); the rows surface was extended in
[0004](0004-queryspec-and-snapshot-paging.md)

## Context

`SQLiteCore` is the engine package. Today only the app uses it, but App Intents and extensions
are expected to reuse it, so its public surface should be deliberate. In the spike everything was
`public`, and a few GRDB types leaked through it.

## Decision

The public API is the read-only browsing surface below. Everything else is internal.

| Area | Public API |
|---|---|
| Opening | `SQLiteDatabase` (`init(url:mode:)`, `url`, `mode`, `header`, `makeBackgroundConnection()`, `interrupt()`), `OpenMode`, `DatabaseFileHeader`, `RelatedItemAccess`, `SidecarKind`, `SidecarStatus` |
| Metadata | `info()` → `DatabaseInfo`; `schema()` → `DatabaseSchema`, `TableSummary`, `TableRef`; `describe(_:)` → `TableDescription`, `ColumnInfo`, `ForeignKeyInfo`, `IndexInfo`, `RowKey`, `Affinity`, `ColumnPresentation`; `structure(of:)` → `TableStructure`, `TriggerInfo` |
| Rows | `QuerySpec`, `Filter`, `BrowseQuery` (`init(_:spec:)`), `SortSpec`, `RowCursor`, `PageStart`, `fetchPage(_:start:limit:)` → `Page`, `fetchValue(_:column:at:)`, `TableBrowser` (`scan(on:)` → `AnchorBatch`, `LoadedPage`); see [0004](0004-queryspec-and-snapshot-paging.md) |
| Counting | `estimatedRowCount(_:)`, `exactRowCount(_:)`, `rowidRange(_:)`, `RowCount` |
| Values | `Cell`, `StorageClass`, GRDB's `DatabaseValue`, `String.sqlIdentifier` |
| Errors | `SQLiteCoreError`, plus `CancellationError` (see [0003](0003-cancellation-and-errors.md)) |

Rules for that surface:

1. **GRDB is an implementation detail, except `DatabaseValue`.** No public signature mentions
   `Database`, `DatabaseQueue`, `Row`, `StatementArguments` or `DatabaseError`. `DatabaseValue`
   is kept on purpose: it's a `Sendable`, `Hashable` enum over SQLite's five storage classes,
   and wrapping it would copy every cell of every page while scrolling. `SQLiteCore` re-exports
   it with `public import GRDB`.
2. **Read-only.** Nothing public writes to a database. Editing will be a separate type that
   writes through GRDB transactions (spike finding), with its own decision record.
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
- The app no longer imports GRDB to inspect errors (see 0003). It still imports GRDB in
  `CellContent.swift` to switch over `DatabaseValue.storage`, as rule 1 allows.

- Phase 2 added `structure(of:)`, which reads a table's `CREATE` statement and triggers even
  when SQLite can't describe the table (it reports why in `TableStructure.unavailable` instead
  of throwing), and `IndexInfo.sql`.

## Stability policy

Until 1.0, `SQLiteCore` is versioned with the app and has no semantic version of its own. A pull
request that changes the surface above updates this note and the app in the same change. Before
the first App Intent or extension that depends on `SQLiteCore` ships, add
`swift package diagnose-api-breaking-changes <last release tag>` to CI so the surface can't drift
unnoticed.
