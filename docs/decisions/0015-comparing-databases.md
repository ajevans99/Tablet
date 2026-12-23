# 0015: Comparing two databases

**Status:** accepted (December 2026)

## Context

Testing a migration means asking what it changed: which tables, columns and indexes it added,
dropped or redefined, and which rows it rewrote. Apple developers do the same with a simulator
app's store before and after a model version bump. Without a tool you dump both files and diff
the text, which loses storage classes (`1` and `'1'` dump alike in some tools) and doesn't scale
past small tables.

## Decision

### One connection, the other file attached

`DatabaseComparison` (SQLiteCore, `Comparison.swift`) opens the "before" database read-only, as
the app does, and attaches the "after" one to the same connection as schema `after`. Comparing
rows is then one SQL statement per kind of difference, run by SQLite over both files, with nothing
copied into Swift. `ATTACH` can't run inside a transaction, and GRDB's `read` opens one, so
`SQLiteDatabase.attach` uses `writeWithoutTransaction`. The connection is read-only, so the
attached file is too. A WAL database "after" whose sidecars can't be opened is attached
`immutable`, the same fallback the app uses when it opens one, and the window says so.

### Schema

Every table, view, index and trigger in each `sqlite_schema` is matched by type and by SQLite's
case-folded name. The comparison leaves out SQLite's own objects, the indexes it makes for
constraints and virtual tables' shadow tables. Objects are added, removed, changed or the same. A
change is a difference in the `CREATE` statement once runs of whitespace are collapsed, so
reindenting isn't one. For a changed table, `pragma_table_xinfo` on both sides lists the columns
that were added, removed or redefined (type, `NOT NULL`, default, place in the primary key,
generated). `user_version` is shown beside the changes, since migrations usually bump it.

### Rows

Rows are matched by the table's declared primary key when matching by it is one to one. Both sides
must declare the same key columns with the same collations, read from the index SQLite keeps for
the key. Neither side may hold a NULL in it, which SQLite allows in a rowid table's key for
compatibility: NULLs would all match one another and multiply rows in the join. Otherwise rows are
matched by rowid if both are rowid tables. A `WITHOUT ROWID` table whose key changed can't be
matched, and the window says so rather than guessing. The columns compared are those both sides
have, outside the key. Columns on only one side are named but not compared. Virtual tables (FTS,
R*Tree) are listed, with their SQL, but their rows aren't compared. Their shadow tables are left
out.

A row is changed when any compared column differs byte for byte:
`(o.c IS NOT n.c COLLATE BINARY OR typeof(o.c) <> typeof(n.c))`. So `'abc'` and `'ABC'` differ even
in a `NOCASE` column, and `1`, `1.0` and `'1'` all differ from one another. A migration that
changes how a value is stored has changed the row. The key is matched under its own collation, so
its index serves the lookups. It's then compared byte for byte too, so lowercasing a `NOCASE`
email key shows as a changed key rather than no change. Removed and added rows are `NOT EXISTS`
lookups on the key.

Each kind of difference lists its first 100 rows in key order, with TEXT cut to 200 characters
and BLOBs to their first 16 bytes. That's enough to show a UUID key in full, in hex. Only when a
list is full does a second statement count the rest, so a table with few differences is scanned
once per kind. Two copies of a million-row table with a handful of differences compare in about
1.1 s (M-series, warm cache), down from about 2 s when every kind was counted separately.

### The window

File > Compare With… (enabled when a database window is in front) asks for the "after" file. It then
asks for that file's sidecars, as opening it would, and opens a comparison window. That window is a
`WindowGroup` keyed by a UUID that names the model, and it isn't restored, because the chosen file's
sandbox access lasts only for this run. The sidebar shows Schema, with its number of changes, and
every table. Each table shows Added or Removed, a pencil when its definition changed, Virtual for a
virtual table, and `−removed +added ~changed` counts once its rows are compared. Rows are compared
one table at a time, the selected table first, and closing the window cancels the comparison by
interrupting the statement. Only Differences hides tables that are the same. Core Data and SwiftData
tables show their entity names, taken from the "before" store's model.

A table shows its row counts on each side, what its rows were matched by, and counts of removed,
added, changed and unchanged rows. Changed rows list only the columns that differ, before and after,
with the storage class beside each value when that is what changed. Added and removed rows are a
table of their keys and values.

## Consequences

- The "before" side is always the open database and the "after" side a file you pick. To compare
  the other way round, open the other file.
- Rows of views and virtual tables aren't compared, only their SQL. Neither are rows of tables that
  exist on one side only.
- A changed BLOB shows its first 16 bytes and its size on each side. Two BLOBs of one size that
  differ only after that look alike, though the row is still listed as changed.
- A comparison is a scan of both tables. The model compares tables one after another rather than
  in parallel, since a single connection serializes them anyway, and the selected table moves to
  the front of the queue.
- There's no export of the differences yet. The SQL that finds them is in `RowComparisonPlan` if
  an export or an MCP tool turns out to be wanted.
