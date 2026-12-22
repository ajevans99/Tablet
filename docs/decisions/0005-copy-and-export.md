# 0005: Copying and exporting rows

**Status:** accepted, Phase 2 (December 2026)

## Context

The spike left copy unimplemented. Phase 2 adds copying cells and rows, and exporting a table
or a filtered, sorted result to a file. The grid only holds previews of long values (truncated
text, BLOB sizes), so neither can be built from what's on screen. Exports can be far larger than
memory: `attachments` in the 10 GB fixture would be a 16 GB CSV.

## Decision

### One writer for the clipboard and for files

`RowWriter(format:columns:includesHeader:)` formats rows as `RowFormat.csv`, `.tsv` or `.json`.
`text(_:)` returns a string for the clipboard; the export streams the same bytes to a file.
Values keep their storage class wherever the format can express it:

| Value | CSV and TSV | JSON |
|---|---|---|
| NULL | empty field | `null` |
| empty TEXT | `""` | `""` |
| INTEGER, REAL | digits; REAL in the shortest form that reads back exactly | number |
| REAL ±infinity | `Inf`, `-Inf`, as SQLite prints them | `9e999`, `-9e999`, as SQLite's JSON functions write them |
| TEXT | as is; quoted only when it holds the separator, a quote or a line break | string |
| BLOB | uppercase hex | base64 string |

- An unquoted empty field is NULL and a quoted one is an empty string, the convention
  PostgreSQL's `COPY … CSV` uses, so the difference survives a round trip.
- CSV follows RFC 4180, with CRLF line endings. TSV uses LF and the same quoting, which is what
  Numbers and Excel expect when pasting.
- JSON is an array with one object per line, keyed by column name. A view can repeat a name, so
  later ones become `name_2`, `name_3`, and so on.
- Files are UTF-8 without a byte-order mark.

### Whole values, fetched again

`fetchValues(_:at:)` reads the rows at the given `RowLocator`s with every column in full, in the
order given. Positions next to each other are read with one `LIMIT … OFFSET`, keys with a
cached statement, and rows deleted since are left out. Copy uses it, so a copied row has the
same values as the database, not the grid's previews.

The app caps a copy at 100,000 rows and suggests exporting larger selections, so the clipboard
never holds more than a few hundred megabytes.

### Exports stream from one read

`export(_:as:to:progress:)` writes every row of a `BrowseQuery` (its filter, sort and limit)
and returns the number of rows.

- It runs in one read transaction, so the file is a consistent snapshot even if another process
  writes meanwhile.
- Rows stream from a cursor into a 1 MB buffer, so memory stays flat whatever the size.
- `progress` reports the rows written about ten times a second.
- The query is the browse query itself (`SELECT` columns `FROM` the table with the filter and
  sort), never a wrapped subquery.
- If it fails or is cancelled, the partial file is removed. Cancelling interrupts the running
  statement, as with every other read ([0003](0003-cancellation-and-errors.md)).
- File errors throw `SQLiteCoreError.cannotWrite(url:underlying:)`.

The app runs exports on a connection of their own (`makeBackgroundConnection()`), so browsing
and other windows carry on. Measured on million.sqlite (M5 Max, warm page cache, release build),
exporting all of `events` (1M rows, 9 columns):

| Format | Time | Size |
|---|---|---|
| CSV | 1.31–1.35 s | 472 MB |
| TSV | 1.32–1.38 s | 470 MB |
| JSON | 1.84 s | 507 MB |

Copying 100,000 of those rows as TSV takes 79 ms to fetch and 96 ms to format (46 MB). On the
10 GB fixture the grid scrolls normally during an export, and Stop ends it at once and removes
the partial file.

### Public API changes

These update the table in [0002](0002-sqlitecore-public-api.md):

- Added: `RowFormat`, `RowWriter` (`init(format:columns:includesHeader:)`, `text(_:)`),
  `SQLiteDatabase.fetchValues(_:at:)`, `SQLiteDatabase.export(_:as:to:progress:)` and
  `SQLiteCoreError.cannotWrite`.
- The streaming methods of `RowWriter` stay internal; only `export` uses them.

## Consequences

- Copying a selection costs a query, not a read of the grid's cache: under 0.2 s for the
  maximum of 100,000 rows. The clipboard is set when it finishes.
- BLOBs in CSV become hex, which doubles their size. That's the price of a lossless text format;
  JSON's base64 is a third smaller.
- The value conventions above are now part of the file format people depend on. Change them only
  with a new decision.

## Revisit when

- Exports need other formats (SQL `INSERT` statements, Excel, Parquet) or options (delimiter,
  header, NULL text). `RowWriter` is the place for them.
- ~~The SQL editor arrives.~~ Query results export through the same path, because a query is a
  relation; see [0006](0006-sql-queries.md).
