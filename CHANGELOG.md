# Changelog

This file lists all notable changes to Tablet. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/). The release workflow uses the section for a tag's
version as that GitHub release's notes; see [docs/release.md](docs/release.md).

## [1.0.0] - Unreleased

The first public release: a native SQLite browser for macOS 27 on Apple silicon.

### Added

- Opens databases of any size, in the App Sandbox, and shows the first rows of a 10 GB file in under
  a second.
- A virtualized grid that keeps each value's storage class visible (numbers, text, NULL, and
  BLOBs), with pinned row numbers, remembered column widths, row density, and alternating row
  colors.
- Sorting by any column, with or without an index, and filtering by values or conditions such as
  `amount > 100` or `note is null`.
- A Structure view with columns, indexes, foreign keys, triggers, and the `CREATE` statement.
- An inspector for the focused cell (JSON, images, property lists, hex, and dates) and the
  database. Double-click a cell or press Return to open it.
- Jump To (⌘K) for tables, views, and columns.
- Foreign keys you can follow: click the arrow next to a key value, Command-click the value, or use
  the context menu or the inspector, which previews the referenced row. Back and Forward (⌘[ and
  ⌘]) are in the toolbar and the Go menu, and Tablet tells you when a key is NULL or refers to a
  missing row.
- A diagram of every table and the foreign keys between them (⌘3), laid out in columns from
  referenced tables to the tables that refer to them, with zoom and Keys Only.
- Referenced By: The inspector shows the rows in other tables that refer to the focused row,
  counted per foreign key, and opens them. The Structure view lists the keys that refer to a table.
- Column statistics in the inspector for the focused column across the filtered rows: NULLs,
  distinct values, storage classes, range, mean, a histogram, and the most common values, each
  with a filter button.
- Core Data and SwiftData support, using the model saved in the store: entity and attribute names,
  decoded entity numbers and dates, and relationships as foreign keys that you can follow, see
  under Referenced By, and view in the diagram.
- iOS Simulator databases in the welcome window, grouped by device and app, once you grant access
  to the simulator folder.
- Quick Look previews in Finder that show a database's tables, their row counts, and the first
  rows of a few tables, with Core Data and SwiftData names.
- Compare With… (File menu) compares the open database with another file: schema changes by
  table, column, index, view, and trigger, and each table's removed, added, and changed rows,
  matched by primary key, with changed values side by side.
- Copying as tab-separated text or JSON, and exporting to CSV, TSV, or JSON.
- SQL queries (⌥⌘N): an editor with syntax highlighting that runs the statement at the insertion
  point (⌘Return); completion of columns, clauses, and whole joins from foreign keys, in a bar above
  the keyboard on iPhone and iPad; Format (⌥⌘L), which also lays out what Apple Intelligence writes;
  underlined mistakes, with plain explanations and fixes you can apply with a click; results in the same grid, with sorting,
  filters, export, and followable foreign keys; `PRAGMA` and `EXPLAIN` output; and saved queries
  and history for each database.
- Apple Intelligence, on your device: describe the rows you want and get SQL to check and run,
  filter a table with a phrase such as "over 500 pages, cheapest first", and have a query explained.
  New queries are named for what they show.
- Live updates: Changes other apps make to an open database appear within about a second, in
  place, keeping the sort, filter, selection, and scroll position. New, altered, and dropped
  tables update too.
- An MCP server for AI assistants, off until you turn it on in Settings. Assistants on your Mac
  can list and describe tables, run read-only queries, read the selected rows, and show a table or
  query in Tablet's window. It accepts only local connections that have the access token.
- Shortcuts actions for the databases you've opened: Count Rows, Export Table, Run SQL, Run Saved
  Query, Get Database Schema, Open Database, and Show Table. Ask About Database answers questions
  with SQL written by Apple Intelligence's on-device model. App Shortcuts work with Siri, and
  Spotlight finds your databases and tables.
- Tabs, and databases that open as you left them, with their queries, even after you rename or move
  them.
- A clear message when an open database is moved to the Trash or deleted, or when its newest changes
  can't be read.
- A welcome window with recent databases, a Settings window, and Help menu links.
- Small animations that show what happened: a confirmation after copying, a flash on the row a
  foreign key or Back lands on, a sliding highlight in Jump To, and Run turning into Stop. When a
  filter matches no rows, Tablet says so and offers to clear it. Spinners appear only for loads
  long enough to notice. With Reduce Motion on, movement becomes a fade or is left out.
- Usage data that helps improve Tablet and doesn't identify you. It never includes your databases,
  their names, or your queries. To turn it off, use Share usage data in Settings.
- Signed with Developer ID and notarized by Apple; also available through Homebrew.

[1.0.0]: https://github.com/ajevans99/Tablet/releases/tag/v1.0.0
