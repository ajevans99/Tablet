# 0011: Column statistics

**Status:** accepted (December 2026)

## Context

Before filtering or sorting, it helps to know what a column holds: how many values are NULL, how
many differ, whether numbers are hiding as text, the range, how values are spread, and which ones
are common. SQLite keeps no statistics a viewer can use (`sqlite_stat1` has only index row
estimates, when `ANALYZE` has run at all), so they have to be counted, and a table can have
hundreds of millions of rows.

## Decision

### Three passes over the rows the grid shows

`SQLiteDatabase.columnStatistics(_:column:limit:)` takes the grid's `BrowseQuery`, so statistics
cover the rows the filters match; sort is ignored because it changes nothing. It reads the column
as `WITH s(v) AS (SELECT column FROM table WHERE … LIMIT ?)`, in one read, with three statements:

1. **Summary**: rows, NULLs, distinct values, the count of each storage class, `min` and `max` in
   SQLite's order across classes, the mean of the numbers, and the shortest, longest and average
   length of text (characters) and BLOBs (bytes). `count(DISTINCT v)` uses the column's collation,
   so a `NOCASE` column counts `x` and `X` once.
2. **Histogram** of the numbers. Integers spanning fewer than 30 values get a bar each, worked out
   with 64-bit integers so values near the ends of the range don't round together; other numbers
   get 20 equal ranges, the maximum in the last. Infinities, which a REAL column can hold, aren't
   placed, and a range too wide for a `Double` (such as -1e308 to 1e308) gets no histogram rather
   than a wrong one.
3. **Most common**: up to 10 values with their counts, skipped when every value differs. Text is
   cut to 200 characters and BLOBs to 64 bytes so a column of documents doesn't fill memory.

### The first million rows, unless asked

Reading a column costs about as much as reading the table, so by default only the first
1,000,000 matching rows are read (in whatever order SQLite finds them, usually the rowid order),
and the inspector says so, with a Read All Rows button for that column. Asking for all rows
applies to that grid and column only; another column or table starts at a million again.

### Its own connection

The grid, Referenced By counts and statistics each have a connection, so a long statistics read
never delays scrolling. Cancelling (selecting another column, closing the inspector) interrupts
the running statement. The connection is replaced when the database is reopened after a change
of file, like the others. Statistics read again when the filters change or another app writes
to the database.

### In the inspector

A Column pane beside Selection and Database shows the focused cell's column. Sorting or
filtering clears the grid's focused cell, so the pane remembers the last column focused in that
grid and keeps showing it, now over the new rows. The previous numbers stay on screen while new
ones are counted. A most common value read in full has a button that adds `column = value` to the
filter bar, matching it as stored.

## Consequences

- Statistics of a partly read column describe those rows, not the table; the pane says "First
  1,000,000" rather than a total.
- Numbers stored as text aren't in the histogram or mean; the Stored As line shows the mix, which
  is often the more useful finding.
- No statistics are cached. Reading a million cached rows of a REAL column with 20,000 distinct
  values takes about a second in all (0.49 s for the summary, 0.20 s for the histogram, 0.27 s
  for the most common values), and a cache would have to be invalidated by every write.
