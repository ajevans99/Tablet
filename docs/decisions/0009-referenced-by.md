# 0009: Referenced By (foreign keys in reverse)

**Status:** accepted (December 2026)

## Context

Following a foreign key goes from a row to the row it refers to. The reverse question is just as
common when exploring: which orders belong to this customer? SQLite only records foreign keys
in the table that declares them, so answering it means reading every table's keys. Counting the
referring rows can also be expensive: a key without an index means a full scan of the referring
table, and Tablet is often pointed at databases of many gigabytes.

## Decision

### Find incoming keys in one query

`SQLiteDatabase.incomingForeignKeys(to:)` joins `pragma_table_list` with
`pragma_foreign_key_list` in one statement and keeps the keys whose `table` names the given
table (case-insensitively, as SQLite resolves it). Only the main schema's tables are searched;
SQLite doesn't enforce keys across attached schemas. A table's own keys count (a manager's
`employees.manager_id`). `TableStructure.referencedBy` carries the result to the Structure tab
and the MCP server's `describe_table`. The window's session caches it per table until the schema
changes.

### Compare as SQLite does

`IncomingForeignKey.filters(referringTo:in:)` builds an equality filter on each referring column
from the referenced row's stored value, so `'00123'` stays text and the referring column's affinity
applies, as in forward navigation. SQLite compares a key using the referenced column's collating
sequence, which must match the unique index the key relies on. The filter takes that collation
from the index (`IndexInfo.collations`, from `pragma_index_xinfo`) and adds `COLLATE NOCASE` or
`COLLATE RTRIM` when it isn't `BINARY`, so a key to a `NOCASE` column finds `'abc'` for
`'ABC'`. Other collations are defined by apps and aren't available to Tablet, so they fall back to
`BINARY`.

### Count only what's cheap, off the main connection

The inspector's Referenced By section counts the referring rows of the focused row for each key,
on a connection of its own so it never waits behind the grid. A count stops at 1,001
(`SELECT count(*) FROM (SELECT 1 … LIMIT ?)`) and shows "1,000+". It's skipped ("Not counted")
when the referring table's estimated row count is over 200,000 and no index leading with the key's
first column, in the filter's collation, can find the rows. Without the index, finding few or no
matches reads every row. Counts are cancelled when the focused row changes, and run again after a
refresh. Truncated values (long text keys) aren't counted; showing the rows reads them whole.

### Show the rows like any other arrival

The arrow on a key opens the referring table filtered to the rows that refer to the focused row,
reading the key values whole first. It reuses forward navigation's history, so Back (⌘[) returns,
and the status bar's chip names the row ("Rows of orders that refer to customers (id = 7)").
The "no row matches" overlay is only for forward arrivals: zero referring rows isn't an error.

## Consequences

- One extra query per table the inspector shows a row of, then none until the schema changes.
- One extra connection per window, opened the first time a count runs.
- Large tables without an index for a key show "Not counted"; the rows can still be shown, at the
  cost of a scan the grid can stop (⌘.).

## Revisit when

- The ER diagram lands: it can reuse `incomingForeignKeys(to:)` or read every key at once.
- Core Data stores are supported: their relationships aren't declared as foreign keys, so
  synthesized keys must feed the same API.
