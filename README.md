<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-dark.png">
    <img src="docs/images/icon.png" alt="Tablet's icon: a stone tablet engraved with a table, crossed by a violet selected row" width="128" height="128">
  </picture>
</p>

# Tablet

A native macOS SQLite browser. Open source under the [MIT License](LICENSE).

Tablet opens databases of any size read-only, browses tables in a virtualized AppKit grid
that keeps each value's SQLite storage class visible (numbers, text, NULL, BLOBs), and runs
in the App Sandbox. It's built with SwiftUI's 2027 document API, `NSTableView`, and
[GRDB](https://github.com/groue/GRDB.swift).

> **Status:** 0.1, the read-only browser, with read-only SQL queries; no editing yet. What's
> changed in each version is in [CHANGELOG.md](CHANGELOG.md). Spike measurements and findings are
> in [docs/spike-results.md](docs/spike-results.md), and engine decisions in
> [docs/decisions](docs/decisions/README.md). To help, start with [CONTRIBUTING.md](CONTRIBUTING.md).

## Install

Tablet needs macOS 27 on Apple silicon.

- **Download** `Tablet-<version>.dmg` from [Releases](https://github.com/ajevans99/Tablet/releases),
  open it and drag Tablet to Applications.
- **Homebrew:** `brew install --cask ajevans99/tap/tablet`, and later
  `brew upgrade --cask tablet`.

Releases are signed with Developer ID and notarized by Apple, so they open without a Gatekeeper
warning. Each has a SHA-256 checksum and a build attestation:
`gh attestation verify Tablet-<version>.dmg --repo ajevans99/Tablet`.

When Tablet opens with nothing to show, its welcome window lists recent databases; open one, click
Open Database…, or drop a file on the window. Settings (⌘,) has row density, alternating rows and
an option to show performance details (page and open timings).

## Browsing

- **Row numbers** stay pinned at the leading edge while you scroll sideways. Click the corner
  above them to go back to the table's natural order.
- **Rows** are separated by hairlines; View ▸ Alternating Row Colors switches to stripes, and
  View ▸ Row Density picks compact, regular or comfortable rows.
- **Column widths** you set by dragging are remembered per table and database, in Tablet's own
  preferences (never in the database). Columns you haven't resized fit their contents, and widen
  when a sort or filter brings longer values to the top.
- **Sort** by clicking a column header. Sorting a million-row table by a column without an index
  takes about half a second in the background; the status bar says "not indexed" until then, and
  rows are browsable meanwhile. Until the first sorted rows arrive, the rows you were looking at
  stay on screen, dimmed, rather than leaving the grid blank; the same goes for a filter.
- **Filter** with the search field in the toolbar (⌘F). Type a value to find rows where any
  column contains it, or a condition on a column: `amount > 100`, `name contains smith`,
  `note is null`, `"Order Date" >= 2024-01-01`. Press Return to keep a filter as a token and add
  another; all tokens must match. The status bar shows the number of matches, and Stop (⌘.)
  goes back to the previous rows while a filter or sort is still running.
- **Structure** (⌘2, or the switch in the toolbar) lists columns with their
  declared types and constraints, indexes, foreign keys (click one to open the referenced
  table), the keys in other tables that refer to this one (Referenced By), triggers and the
  table's `CREATE` statement. Virtual tables that need a SQLite module
  macOS doesn't include, such as sqlite-vec's `vec0`, open here with a note naming the module.
- **Inspector** (⌃⌘I, Return on a selected row, or double-click a cell) shows the focused cell in full: its storage
  class (and a warning when it doesn't match the column's affinity), JSON as an outline, images,
  property lists, a hex dump for other BLOBs, and readings such as hexadecimal, Unix and Julian
  dates, ISO dates and links. Below it are all of the row's values; pick one to focus it. Move
  the focused cell with ← and →, and Esc clears the selection.
- **Keyboard**: the arrow keys move the selection and the focused cell, and typing the start of a
  value jumps to the next row whose focused column (or, with no cell focused, sort column) begins
  with it. Type-select only looks through rows already loaded (those near where you've scrolled,
  up to about 24,000). Every cell, the structure tables and the inspector have VoiceOver labels; see
  [Accessibility](docs/spike-results.md#accessibility) for what has and hasn't been checked.
- **Tabs**: File ▸ Open in New Tab… (⌘T) or the + in the tab bar opens databases as tabs of the
  current window; Window ▸ Merge All Windows gathers them. Windows come back after a relaunch as
  they were left: the table, its sort and filter, the focused cell, and the sidebar and inspector.
  The File menu leaves out the document commands that don't apply to a read-only viewer (New, Save,
  Duplicate, Rename, Move To, Revert To); Share is still there.
- **Diagram** (⌘3) draws every table and the foreign keys between them, each table to the right
  of the tables it refers to, starting at the selected table. Click a table to select it,
  double-click it to show its rows; hover over one to highlight its keys. Keys Only hides the
  other columns of large schemas; pinch or use ⌘= / ⌘- / ⌘0 to zoom.
- **Jump To** (⌘K) finds any table, view or column by a few of its letters. Type `orders.tot` to
  narrow columns to a table; choosing a column selects a row and focuses that column.
- **Foreign keys**: an arrow after a column's name marks a foreign key. Hover over one of its values
  and click the arrow that appears, ⌘-click the value, right-click for Open Referenced Row, or use
  Open in the inspector, to show the row it refers to. The inspector also previews that row (its
  name or title when it has one) and says when no row matches. Keys compare exactly as SQLite
  stores them, so a text key such as `'00123'` finds its row. Go ▸ Back (⌘[) and Forward (⌘]), or
  the arrows in the toolbar, move between the places you've been; the status bar shows which key
  brought you to the rows on screen.
- **Referenced By**: the inspector lists the foreign keys in other tables that refer to the
  focused row, with how many rows refer to it through each, and an arrow that shows those rows.
  Counts stop at 1,000, and are skipped for large tables without an index for the key, which would
  have to be read in full.
- **Column statistics**: the inspector's Column pane describes the focused cell's column over the
  rows the filters match: NULLs, distinct values, how values are stored, the minimum, maximum and
  mean, text lengths, a histogram of the numbers, and the most common values, each with a button
  that filters to it. Only the first million rows are read until you click Read All Rows.
- **Core Data and SwiftData stores** show their model: entities instead of `ZLIBRARYITEM`,
  attribute names instead of `ZFIRSTNAME` (SQL names are in help tags and still work in filters),
  `Z_ENT` as entity names, dates as dates rather than seconds since 2001, and relationships as
  foreign keys you can follow, list under Referenced By, and see in the diagram. The sidebar groups
  Entities, Join Tables and Core Data's own tables.
- **iOS Simulator databases**: the Simulators tab of the welcome window (or File ▸ Open from
  Simulator…) lists the SQLite databases of the apps you've run in each simulator, booted ones
  first, with app groups beside their apps. Tablet asks once for permission to read the
  simulator folder and remembers it.
- **Quick Look**: press Space on a database in Finder to see its tables with their row counts
  and the first rows of a few, with Core Data names, without opening it.
- **Compare databases**: File ▸ Compare With… compares the open database with another file, such
  as a copy taken after a migration. It lists the tables, columns, indexes, views and triggers that
  were added, removed or redefined, and for each table the rows that were removed, added or
  changed, matched by primary key, with the changed values side by side. Values stored differently
  (`1` and `'1'`) count as changed.
- **Copy** (⌘C) copies the selected rows as tab-separated text that pastes into Numbers or Excel,
  with every value in full. Edit ▸ Copy with Column Names (⌥⌘C) adds a header line, Copy as JSON
  gives typed JSON, and Copy Cell Value (⇧⌘C) copies the focused cell. Right-click a row for the
  same commands. Up to 100,000 rows at a time; export larger selections.
- **Queries**: Query ▸ New Query (⌥⌘N), the + New Query row in the sidebar, or New Query on a
  table's context menu opens a SQL editor with syntax colors. ⌘Return runs the selection, or the
  statement the cursor is in, so one query can hold several statements. Esc completes table,
  column and function names, and typing `orders.` or an alias such as `o.` offers that table's
  columns. Results appear in the same grid as a table, so sorting, filters, copy, export, the
  inspector and foreign keys work on them too: a column that comes straight from a foreign key
  (`o.customer_id AS buyer`) can still be followed. Only statements that read run (`SELECT`,
  `WITH`, `VALUES`, `EXPLAIN`, and pragmas that report, such as `PRAGMA table_info(orders)`).
  Queries and a History menu of the statements you've run are kept per database in Tablet's own
  storage, never in the database; rename, duplicate or delete a query from its context menu.
  Details are in [0006](docs/decisions/0006-sql-queries.md).
- **Changes** another app makes to an open database appear within about a second: the rows on
  screen are read again in place, keeping the sort, filter, selection and scroll position, and
  new or dropped tables and columns show up. "Updated" appears briefly in the status bar. Turn
  it off in Settings. Details are in [0007](docs/decisions/0007-live-changes.md).
- **AI assistants** such as Claude Code, Codex and VS Code can read the databases open in
  Tablet over the Model Context Protocol: turn on Settings ▸ MCP Server, then copy the
  configuration (or the `claude mcp add` command) into the assistant. It can list tables,
  describe them, run read-only queries, see the rows you've selected, and show a table, filter
  or query in your window. The server listens on `127.0.0.1` only and needs the access token in
  that configuration. Details are in [0008](docs/decisions/0008-mcp-server.md).
- **Export** with File ▸ Export Rows: CSV, TSV or JSON of the current table, view or query
  result, with its filter and sort, every row in full. It runs in the background with progress
  and Stop in the status bar (a million rows take about 1.5 s). NULL is an empty field and an
  empty string is `""`; BLOBs are hex in CSV and TSV and base64 in JSON. Details are in
  [0005](docs/decisions/0005-copy-and-export.md).

## Keyboard shortcuts

| Keys | Does |
|---|---|
| ⌘O | Open a database |
| ⌘T | Open a database in a new tab of this window |
| ⇧⌘1 | Show the welcome window (recent databases) |
| ⌘1 / ⌘2 / ⌘3 | Show the table's data / structure / the diagram of all tables |
| ⌃⌘S | Show or hide the sidebar |
| ⌃⌘I | Show or hide the inspector |
| ⌘K | Jump to a table, view or column |
| ⌘F | Filter rows (Return keeps a filter as a token) |
| ⌥⌘N | New query |
| ⌘Return | Run the selection, or the statement the cursor is in |
| Esc (in a query) | Complete a table, column or function name |
| ⌘. | Stop a running query, or a sort or filter (going back to the previous rows) |
| ⌘[ | Go back, for example after following a foreign key |
| ⌘] | Go forward again |
| Double-click | Show the cell in the inspector, opening it if it's closed |
| ⌘-click | Follow the foreign key in a cell |
| ↑ ↓ ← → | Move the selection and the focused cell |
| Return | Show the selected row in the inspector |
| Esc | Clear the selection |
| Type letters | Jump to the next row whose focused (or sort) column starts with them |
| ⌘C | Copy the selected rows as tab-separated text |
| ⌥⌘C | Copy with column names |
| ⇧⌘C | Copy the focused cell's value |
| ⌘, | Settings |
| ⌘? | Tablet Help (this page) |

## Requirements

- macOS 27 on Apple silicon.
- **Xcode 27.0 or later** to build. The project uses Xcode's JSON project format
  (`Tablet.xcodeproj/project.xcproj`), which Xcode 27.0, 27.1 and 27.3 all open and build.
- **Xcode 27.3 or later** to edit or reformat the project file. Only 27.3 ships
  `xcprojformatter`, and 27.2 is the first version that writes the JSON format by default.
  While 27.3 is in beta you can use it without changing `xcode-select`:

  ```sh
  export DEVELOPER_DIR=/Applications/Xcode-27.3.0-Beta.2.app/Contents/Developer
  ```

No Apple Developer account is needed. Builds are signed ad hoc ("Sign to Run Locally") and
keep the App Sandbox and hardened runtime, so you run what ships.

## Build, run and test

```sh
# App (Release build in .build/DerivedData/Build/Products/Release/Tablet.app)
xcodebuild -project Tablet.xcodeproj -scheme Tablet -configuration Release \
    -derivedDataPath .build/DerivedData build

# Engine tests (GRDB only, no UI)
(cd SQLiteCore && swift test)

# Check that project.xcproj is in canonical form (needs Xcode 27.3+)
Scripts/check-project-format.sh

# Format Swift sources with swift-format (ships with Xcode); --lint checks without writing
Scripts/format.sh

# Write the odd-case test corpus to Corpus/ to open in the app (the tests generate their own)
Scripts/generate-corpus.sh
```

CI runs the format checks, the engine tests and a Release build on every push and pull
request; see [docs/ci.md](docs/ci.md).

Or open `Tablet.xcodeproj` in Xcode and run the **Tablet** scheme.

## Layout

| Path | What's there |
|---|---|
| `Tablet/` | The app: `App/`, `Document/` (document API adoption), `Model/`, `Grid/` (the `NSTableView` grid), `Views/` (SwiftUI), `MCP/` (the windows the MCP server sees, and its settings). This is a synchronized folder, so new files don't touch the project file. |
| `Tablet/AppIcon.icon` | The app icon in Icon Composer's layered format: an arched stone tablet engraved with a table grid, crossed by a violet glass selected row, over a navy field, as SVG layers (with slate variants for Dark). Open it in Icon Composer (it ships with Xcode) to edit; the system derives the clear and tinted styles from the layers. `docs/images/` has rendered copies for this page. |
| `TabletQuickLook/` | The Quick Look preview extension embedded in the app. It renders SQLiteCore's `DatabasePreview` as HTML. |
| `SQLiteCore/` | Swift package with the database engine: read-only opening, schema introspection, keyset paging, cancellation. Depends only on GRDB, so App Intents and extensions can reuse it. Its `TabletMCP` target is the MCP server (tools and a loopback HTTP server), built on the official MCP Swift SDK. |
| `Config/` | Build settings as `.xcconfig` files (the version is in `Project.xcconfig`), the Info.plists (document types, the Quick Look extension) and export options. |
| `Scripts/` | Project-format check, formatter, test-corpus generator; `Scripts/release/` builds, signs, notarizes and packages releases. |
| `Packaging/` | The Homebrew cask template the release workflow fills in. |
| `Perf/` | Fixture generator, benchmark harness and the performance check. |
| `Probes/` | Throwaway experiments kept as evidence for the spike report. |
| `docs/` | Spike results, CI and release notes, decision records, images for this page. |
| `.github/` | CI workflow, issue and pull request templates. |

Build settings live in `Config/*.xcconfig` rather than in the project file, so changes are
reviewable as plain text.

## Signing for distribution

Releases are built by the Release workflow: pushing a `vX.Y.Z` tag that matches
`MARKETING_VERSION` builds the sandboxed target, signs it with Developer ID, notarizes it and
creates a draft GitHub release; publishing the draft updates the Homebrew cask. One-time setup,
cutting a release, dry runs and building a signed copy locally with `Scripts/release/` are in
[docs/release.md](docs/release.md).

The same target also produces the Mac App Store build: copy `Config/Local.xcconfig.example` to
`Config/Local.xcconfig` (gitignored), set `DEVELOPMENT_TEAM`, then archive and export with
`Config/ExportOptions-AppStore.plist`.

## Performance

The budgets: open a 10 GB database in under a second, and no scroll hitches on a
million-row table. Measured as:

- **Open:** launch to first rows on screen for `large.sqlite` (~10 GB), cold page cache, worst
  of 5 runs at most 1,000 ms.
- **Scroll:** time lost to hitches (frames later than their deadline) on the million-row
  `events` table at 6,000 and 20,000 points/s for 8 s each. The median of 3 runs must stay
  under 5 ms per second of scrolling; single runs are noisy, so one bad run doesn't fail.

Run the check before merging changes to opening, paging, cell formatting or the grid. It isn't
part of CI: it needs a display and a 10 GB fixture. The app launches quietly: no Dock icon, no
focus, and a nearly transparent window that ignores the mouse, so you can keep working. The
window stays on screen because macOS stops rendering windows it can't see; a scroll run whose
window was covered, or whose frames came slower than the screen's refresh rate, is rejected.
Your own work still adds noise, so rerun on an idle Mac if a result is borderline.

```sh
Perf/check.sh               # builds Release, generates fixtures once, runs both budgets
Perf/check.sh --quick       # skips the 10 GB fixture: opens million.sqlite instead
Perf/check.sh --foreground  # shows the app's windows normally (combines with --quick)
APP=/path/to/Tablet.app Perf/check.sh   # check an existing build
```

It exits non-zero if a budget is missed and saves the report in `Perf/Results/` (gitignored).
The individual steps, for experiments:

```sh
Perf/generate.sh            # million.sqlite (1M mixed-type rows) and sidecar fixtures, a few seconds
Perf/generate.sh large      # also large.sqlite (~10 GB); needs ~11 GB free

APP=.build/DerivedData/Build/Products/Release/Tablet.app
swift Perf/bench.swift open   $APP Perf/Fixtures/large.sqlite --runs 5 --cold
swift Perf/bench.swift scroll $APP Perf/Fixtures/million.sqlite --table events
swift Perf/bench.swift scroll $APP Perf/Fixtures/million.sqlite --table events --jump 0.25
```

`--cold` evicts the database from the page cache before each launch (no `sudo` needed).
The app logs machine-readable `TABLET_*` lines that the harness reads:

```sh
log show --last 5m --predicate 'subsystem == "io.github.ajevans99.Tablet"' --style compact | grep TABLET_
```

Sorted and filtered scrolling: add `--sort "note desc"` or `--filter "amount > 10"` to
`bench.swift scroll`. Both `bench.swift` commands also take `--foreground` to show the window
normally.

**Comparing two builds.** One 8 s run is too short to compare builds: a single dropped frame
is 2.08 ms/s, so two or three chance drops fail the gate, and the same build ranged from 0 to
6.35 ms/s in one evening. Alternate the two builds, at least 5 runs each, in both steady and
`--jump 0.25` mode, and fix the rule before looking: a regression is a median more than one
frame (2.08 ms/s) worse **and** a page latency p50 at least 3 ms higher. Page latency is the
steadier signal. When it moves, take a Time Profiler trace of one jump run
(`xcrun xctrace record --template 'Time Profiler' --attach <pid> --time-limit 9s`) rather than
counting hitches. Not done yet: runs at 120 Hz, longer (20–30 s) runs, and an A/B script in
`Perf/`.

Launch arguments for experiments: `-TabletSelectTable <name>`, `-TabletSort "<column> [desc]"`,
`-TabletFilter <text>`, `-TabletScrollBenchmark <seconds>`,
`-TabletScrollSpeed <points/s>`, `-TabletScrollJumpInterval <seconds>`,
`-TabletScrollBenchmarkDelay <seconds>`, `-TabletOpenMode readOnly|immutable`,
`-TabletSidecarAccess NO`, `-TabletFallbackToImmutable NO` and `-TabletQuitWhenDone YES`.
