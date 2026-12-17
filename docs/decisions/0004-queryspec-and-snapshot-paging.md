# 0004: QuerySpec, filtering and snapshot paging

**Status:** accepted, Phase 2 (December 2026)

## Context

Phase 2 adds sorting and filtering to the read-only browser. The request that describes "which
rows, in what order" will also be the model behind saved queries and, later, a Foundation Models
`@Generable` output and an App Intents entity, so it has to be a plain, engine-owned value.

The budget still applies to a sorted or filtered million-row table: no scroll hitches. The spike
measured about 107 ms per page when sorting by an unindexed column at 1M rows, which is far too
slow for every page.

## Decision

### QuerySpec

`QuerySpec` is a `Sendable`, `Hashable`, `Codable` struct with a table (`TableRef`), optional
visible columns, filters, sort terms (`[SortSpec]`) and an optional limit. `Filter` has an optional
column (`nil` means any column), a `Comparison` and a text value. Comparisons:

| Comparison | SQL | Notes |
|---|---|---|
| `contains`, `beginsWith`, `endsWith` | `LIKE ? ESCAPE '\'` | `%`, `_` and `\` in the value are escaped, so they match literally |
| `doesNotContain` | `(c IS NULL OR c NOT LIKE ? ESCAPE '\')` | NULLs count as not containing |
| `equals`, `lessThan` … `greaterThanOrEqual` | `c = ?`, `c < ?` … | the value is bound for the column's affinity (below) |
| `notEquals` | `(c IS NULL OR c <> ?)` | NULLs count as different |
| `isNull`, `isNotNull` | `c IS NULL`, `c IS NOT NULL` | |
| `isEmpty`, `isNotEmpty` | `c IN ('', x'')`, `c NOT IN ('', x'')` | an empty string or empty BLOB, not NULL |

- A filter on any column becomes an `OR` over the visible columns that aren't declared `BLOB`
  (and an `AND` for negative comparisons).
- Values are always bound, and identifiers always go through `sqlIdentifier`.
- Bound parameters have no affinity, so the compiler converts the text the way the column would:
  - columns with TEXT, NUMERIC, INTEGER or REAL affinity convert it themselves;
  - for `BOOLEAN` columns, `true`/`yes` bind as 1 and `false`/`no` as 0;
  - columns with BLOB (no) affinity, such as untyped ones, bind numbers as numbers, so
    `misc = 42` matches the integer 42.

`BrowseQuery(_:spec:)` resolves column names case-insensitively and throws
`SQLiteCoreError.unknownColumn` when one doesn't exist. Specs saved before a schema change fail
cleanly that way.

`Filter(parsing:columns:)` reads what people type in the filter field:

- `amount > 10`, `note is null`, `name contains ab` and `"Odd Name" = 3`;
- column names may be quoted with `"…"`, `` `…` `` or `[…]`; otherwise the longest
  case-insensitive match at a word boundary wins;
- symbol operators: `= == != <> < <= > >= ~ !~ :` (`~` and `:` mean contains);
- word operators: `is`, `is not`, `contains`, `does not contain`, `begins with`/`starts with`,
  `ends with`, `is (not) null` and `is (not) empty`.

Text that doesn't parse becomes `Filter.anyColumn(contains:)` in the app.

The JSON form is pinned by a test (`specsRoundTripThroughJSON`), because saved queries and
window restoration will store it.

### Segmented keyset paging

Keyset predicates of the form `(s > ? OR (s = ? AND rowid > ?) OR s IS NULL)` defeat SQLite's
range planning in the descending direction. On million.sqlite a deep page sorted by an indexed
column scanned the table (190 ms).

The browser now splits each page into segments run in order until the page is full:

1. a row-value comparison `(s, rowid) > (?, ?)`, which SQLite turns into a range search on the
   index;
2. the NULL group, `s IS NULL AND rowid > ?`, which comes first ascending and last descending
   (SQLite sorts NULL lowest).

Every segment is a `SEARCH` in `EXPLAIN QUERY PLAN` (0.05 ms per page in the same measurement),
and a test checks the plan. Sorts on several columns use a nested predicate instead of row
values. `RowCursor` now carries `sortValues: [DatabaseValue]` in place of `sortValue`.

Views have no row key, so a view sorted by a non-unique column could return rows in a different
order on each page. Sorting a view now appends the other columns as tie-breakers. That makes
paging deterministic, at the cost of a wider sort.

### Rowid snapshots

When a rowid table is sorted or filtered, the background scan (`TableBrowser.scan(on:)`) also
records every rowid in browse order, up to `rowidSnapshotLimit` (8 million rows, 64 MB).

- Once the snapshot is complete, any page is `rowid IN (…)` with 256 bound rowids. That is a
  primary-key search, however expensive the sort or filter is.
- Before it's complete, and above the cap, pages use anchors and keyset seeks as before.
- `AnchorBatch` gained `rowids` for this, and batches arrive at least every 100 ms, so a filter
  that matches few rows still shows progress.
- The snapshot is the scan's result at one moment. In read-only mode, another process's writes
  appear only after the spec changes or the table is reselected. Rows deleted since then are
  skipped.

Measurements on million.sqlite (M5 Max), with every page fetched through the snapshot:

- `events` sorted by `note`, an unindexed text column, `DESC`: the snapshot takes about 0.63 s;
  sorted by the unindexed `amount`, 0.41 s. Scrolling at 6,000 and 20,000 pt/s then has no
  hitches (`Perf/bench.swift scroll … --sort "note desc"`).
- Filtered to `name contains ab` and sorted the same way: 16,307 matches in 164 ms.
- On large.sqlite (10 GB, cold page cache), `attachments` (2M rows of 4 KB BLOBs) sorted by
  the unindexed `size`: the snapshot takes 19 s, because every page of the file has to be read.
  Until then the visible page is a full scan of its own, so the grid stops prefetching
  neighboring pages, and when the snapshot completes it restarts pages still running (they took
  38 s before this change). Pages then take under 1 ms.
- Filtered to `is_active = 1` and sorted by the indexed `user_id`: 500,000 matches in 1.4 s,
  because the scan walks the index and reads each row. Pages keep seeking the index meanwhile, so
  scrolling still has no hitches.

### Public API changes

These update the table in [0002](0002-sqlitecore-public-api.md):

- Added: `QuerySpec`, `Filter` and `Filter.Comparison`, `BrowseQuery.init(_:spec:)`,
  `BrowseQuery.limit`, `BrowseQuery.isFiltered`, `TableDescription.browsableColumns`,
  `TableBrowser.scan(on:)`, `TableBrowser.hasCompleteSnapshot`, `AnchorBatch.rowids` and
  `SQLiteCoreError.unknownColumn`.
- Changed:
  - `BrowseQuery.sort` is `[SortSpec]`;
  - `RowCursor.sortValue` became `sortValues`;
  - `SortSpec` and `TableRef` are `Codable`;
  - `TableBrowser.init` takes `rowidSnapshotLimit`.
- Narrowed: `SQLiteDatabase.scanAnchors` is internal. `TableBrowser.scan(on:)` replaces it, and
  only that call knows the snapshot limit.

## Consequences

- No user SQL is involved: filters compile to bound predicates on one table or view. The SQL
  editor will need its own paging (it must not wrap user SQL in a subquery), which is a separate
  decision.
- A filter on a large table without a usable index reads the whole table once in the background
  (about 280 ms for an any-column `LIKE` over 1M rows). Pages near the top appear at once,
  because the first page stops at 256 matches.
- The grid's header sorts by one column. Sorting by several columns works in the engine, and the
  UI can add it later without changing the engine.

## Revisit when

- Tables of more than 8 million rows need fast unindexed sorts: a temporary sorted copy or a
  disk-backed rowid list would remove the cap.
- Editing arrives: snapshots must be invalidated or patched after the app's own writes.
