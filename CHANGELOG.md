# Changelog

All notable changes to Tablet are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/). The release workflow uses the section for a tag's
version as that GitHub Release's notes; see [docs/release.md](docs/release.md).

## [0.1.0] - Unreleased

The first public release: a read-only SQLite browser for macOS 27 on Apple silicon.

### Added

- Opens databases of any size read-only, in the App Sandbox, and shows the first rows of a 10 GB
  file in under a second.
- A virtualized grid that keeps each value's storage class visible (numbers, text, NULL, BLOBs),
  with pinned row numbers, remembered column widths, row density and alternating row colors.
- Sorting by any column, with or without an index, and filtering with values or conditions such as
  `amount > 100` or `note is null`.
- Structure view: columns, indexes, foreign keys, triggers and the `CREATE` statement.
- An inspector for the focused cell (JSON, images, property lists, hex, dates) and the database;
  double-click a cell or press Return to open it.
- Jump To (⌘K) for tables, views and columns.
- Foreign keys you can follow: click the arrow that appears on a key value, ⌘-click it, or use the
  context menu or the inspector, which previews the referenced row. Back and Forward (⌘[ and ⌘])
  in the toolbar and Go menu, and a message when a key is NULL or refers to a missing row.
- A diagram of every table and the foreign keys between them (⌘3), laid out in columns from
  referred-to tables to the tables that refer to them, with zoom and Keys Only.
- Referenced By: the inspector shows the rows in other tables that refer to the focused row,
  counted per foreign key, and opens them; the Structure view lists the keys that refer to a table.
- Column statistics in the inspector: NULLs, distinct values, storage classes, range, mean, a
  histogram and the most common values of the focused column, over the filtered rows, with a
  filter button for each common value.
- Core Data and SwiftData stores show entity and attribute names, entity numbers and dates
  decoded, and relationships as foreign keys for following, Referenced By and the diagram,
  using the model saved in the store.
- The welcome window lists the databases of apps in the iOS Simulator, by device and app, once
  you grant access to the simulator folder.
- Quick Look previews of databases in Finder: the tables with their row counts and the first rows
  of a few, with Core Data and SwiftData names.
- Compare With… (File menu) compares the open database with another file: schema changes by table,
  column, index, view and trigger, and each table's removed, added and changed rows, matched by
  primary key, with changed values side by side.
- Copy as tab-separated text or JSON, and export to CSV, TSV or JSON.
- Read-only SQL queries (⌥⌘N): an editor with syntax colors and name completion that runs the
  statement at the cursor (⌘Return), results in the same grid with sorting, filters, export and
  followable foreign keys, `PRAGMA` and `EXPLAIN` output, and saved queries and history per
  database.
- Changes other apps make to an open database appear within about a second, in place, keeping
  the sort, filter, selection and scroll position. New, altered and dropped tables update too.
- An MCP server for AI assistants, off until turned on in Settings: assistants on the Mac can
  list and describe tables, run read-only queries, read the selected rows, and show a table or
  query in Tablet's window. Local connections with an access token only.
- Tabs, and windows that come back as they were left after a relaunch.
- A welcome window with recent databases, a Settings window, and Help menu links.
- Signed with Developer ID and notarized; also installable with Homebrew.

[0.1.0]: https://github.com/ajevans99/Tablet/releases/tag/v0.1.0
