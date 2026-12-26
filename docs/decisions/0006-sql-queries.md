# 0006: Running SQL queries

**Status:** accepted (December 2026)

## Context

Tablet opens every database read-only, and its grid, sorting, filtering, copy, export, inspector
and foreign-key following all work on a `TableRef` paged with `BrowseQuery`. A SQL editor could
either get its own result view, or feed a query's rows through the same paths so that everything
that works on a table works on a result.

## Decision

### A query is a relation

`SQLiteDatabase.describeQuery(_:name:)` turns one statement into a `TableDescription` whose
`TableRef` has a `subquery`. `TableRef.quoted` returns `(\n<sql>\n)` for it, so `BrowseQuery`
pages, sorts, filters and counts the result exactly as it does a table. The newlines keep a
trailing `--` comment from swallowing the closing parenthesis. A query has
`TableSummary.Kind.query` and `RowKey.none`, so paging uses `LIMIT`/`OFFSET` as for a view, and
its row count is never estimated.

### Only one read-only statement that returns rows

`describeQuery` prepares the statement and refuses it unless:

- it's the only statement (`SQLiteCoreError.multipleStatements`; the editor runs the statement at
  the cursor, or the selection),
- `sqlite3_stmt_readonly` says it doesn't write (`.notReadOnly`), and
- it returns columns (`.noRows`).

The connection is read-only as well, so the check gives a clear message rather than being the only
guard.

### Statements that can't be a subquery

`PRAGMA name(arg)` and `PRAGMA name` become `SELECT * FROM pragma_name(arg)`, which SQLite
provides for reporting pragmas; `PRAGMA name = value`, and pragmas without such a function, are
refused with `.pragmaUnavailable`. `EXPLAIN`, `EXPLAIN QUERY PLAN`
and anything else that fails to prepare as a subquery runs once, and its rows (up to
`SQLiteDatabase.querySnapshotLimit`, 10,000) become a `VALUES` list with literal values. The
result says when it's a snapshot and when it was cut short.

### Columns and foreign keys from the statement

Column declared types and origins come from `sqlite3_column_decltype`,
`sqlite3_column_table_name` and `sqlite3_column_origin_name` (macOS builds SQLite with
`SQLITE_ENABLE_COLUMN_METADATA`). A foreign key of a source table applies to the result when
every column of the key appears exactly once, so `SELECT o.customer_id AS buyer FROM orders o`
can be followed to `customers`. Ambiguous results show no key rather than a wrong one.

### Saved queries and history live outside the database

Queries and the history of statements run are kept in Tablet's Application Support folder, never in
the database, which stays untouched. Each database's are in a file named by its record; see
[0021](0021-remembering-databases.md). History keeps the newest 200 distinct statements.

### Completion and formatting read tokens, not a parse tree

`SQLToken` splits SQL into words, literals, symbols and comments. The editor's colors,
`SQLFormatter` and `SQLCompletionCatalog` all use it. Many of SQLite's keywords can be names too, so
`resolveKeywords()` decides from the words around each one: `ORDER BY desc DESC` sorts by a column
named `desc`.

- **Completion** works out the clause at the cursor, the tables that query reads (with aliases,
  subqueries and `WITH`), and what can come next. It has two styles. `menu` is for the Mac's Esc
  menu. `taps` is for the bar on iPhone and iPad: it adds the space the next tap needs, and offers
  commas, operators and quotation marks, so a query can be written almost without the keyboard. A test
  writes one that way and runs it.
- **Formatting** changes only space and the case of keywords. A clause stays on one line if it fits
  in 60 characters, and otherwise splits at its commas, or its `AND`s and `OR`s. The result doesn't
  depend on how the SQL was laid out before, and formatting it again changes nothing. Statements
  that aren't queries, or whose parentheses or quotes don't match, are left alone.

- **Diagnostics** come from SQLite itself. `diagnose(_:catalog:)` compiles each statement, without
  running it, once typing pauses, and reads the message and `sqlite3_error_offset`. `SQLDiagnoser`
  then says what's wrong in plain words. Where it can, it offers a fix: a missing semicolon, an extra
  comma, a misspelled name. A corrected keyword is offered only if SQLite gets further with it. The
  statement being typed isn't marked for what more typing could solve, such as having no `FROM` yet.

[syntaqlite](https://github.com/LalitMaganti/syntaqlite), which uses SQLite's own grammar, was tried
first (0.14.0). Its formatter is good, but its completion offered nothing after `alias.` and crashed
after text that isn't ASCII, and it would add a Rust build to a project that needs only Xcode.

## Consequences

- Copy, export, the inspector, filters, sorting and Back/Forward work on query results without
  separate code.
- Paging, counting, sorting and filtering a result each run the user's statement again, inside
  the outer query. That's fine for most queries; an expensive one is slow to scroll, and a cached
  result would need its own storage.
- `TableRef.subquery` is part of SQLiteCore's public API. Code that builds SQL from a `TableRef`
  must use `quoted`, never `name`.

## Revisit when

- SQLite stops at a statement's first error. Marking the others too would take a parser.
- Editing arrives: the read-only check moves from a guard to a mode.
- People run queries slow enough that re-running them for sorting hurts: snapshot the result into
  a temporary table on a separate connection.
