<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-dark.png">
    <img src="docs/images/icon.png" alt="Tablet's icon: a white tablet with an asterisk cut through it, on violet" width="128" height="128">
  </picture>
</p>

# Tablet

A native SQLite browser for Mac, iPhone, iPad, and Apple Vision Pro. Open source under the
[MIT License](LICENSE).

Tablet opens databases of any size, follows the keys between tables, and runs SQL. Its virtualized
grid keeps each value's SQLite storage class visible (numbers, text, NULL, and BLOBs), and it runs in
the App Sandbox. It's built with SwiftUI's 2027 document API, `NSTableView` on the Mac,
`UICollectionView` on the other platforms, and [GRDB](https://github.com/groue/GRDB.swift).

> **Status:** Version 0.1 browses and queries databases. It doesn't edit them yet. See
> [CHANGELOG.md](CHANGELOG.md) for the changes in each version,
> [docs/spike-results.md](docs/spike-results.md) for spike measurements and findings, and
> [docs/decisions](docs/decisions/README.md) for engine decisions. To contribute, start with
> [CONTRIBUTING.md](CONTRIBUTING.md).

## Install

Tablet requires macOS 27 on a Mac with Apple silicon.

- **Download** `Tablet-<version>.dmg` from [Releases](https://github.com/ajevans99/Tablet/releases),
  open it, and drag Tablet to Applications.
- **Homebrew:** Run `brew install --cask ajevans99/tap/tablet`. To update, run
  `brew upgrade --cask tablet`.

The iPhone, iPad, and Apple Vision Pro versions aren't in the App Store yet. To try them, build
from source; see [Build, run, and test](#build-run-and-test).

Releases are signed with Developer ID and notarized by Apple, so they open without a Gatekeeper
warning. Each release includes a SHA-256 checksum and a build attestation that you can verify with
`gh attestation verify Tablet-<version>.dmg --repo ajevans99/Tablet`.

When no database is open, the welcome window lists recent databases. Open one, click
Open Database…, or drag a file to the window. Settings (⌘,) includes row density, alternating row
colors, and an option to show performance details (page load and open times).

## Browsing

- **Row numbers** stay pinned to the leading edge as you scroll horizontally. Click the corner
  above them to clear the sort.
- **Rows** are separated by hairlines. Choose View > Alternating Row Colors for stripes, or
  View > Row Density for compact, regular, or comfortable rows.
- **Column widths** you set by dragging are saved per table and database in Tablet's preferences,
  never in the database. Columns you haven't resized fit their contents, and widen when a sort or
  filter brings longer values to the top.
- **Sort** by clicking a column header. Sorting a million-row table by a column without an index
  takes about half a second in the background. Until it finishes, the status bar shows
  "not indexed" and you can keep browsing. The previous rows stay on screen, dimmed, until the
  first sorted rows arrive, and filters work the same way.
- **Filter** with the search field in the toolbar (⌘F). Type a value to find rows where any
  column contains it, or type a condition on a column: `amount > 100`, `name contains smith`,
  `note is null`, or `"Order Date" >= 2024-01-01`. Press Return to keep a filter as a token and
  add another; rows must match every token. The status bar shows the number of matches. While a
  filter or sort is running, Stop (⌘.) returns to the previous rows.
- **Structure** (⌘2, or the switch in the toolbar) lists columns with their declared types and
  constraints, indexes, foreign keys (click one to open the referenced table), the keys in other
  tables that refer to this one (Referenced By), triggers, and the table's `CREATE` statement.
  Virtual tables that need a SQLite module macOS doesn't include, such as sqlite-vec's `vec0`,
  open here with a note naming the module.
- **Inspector** (⌃⌘I, Return on a selected row, or double-click a cell) shows the focused cell in
  full: its storage class (with a warning when it doesn't match the column's affinity), JSON as
  an outline, images, property lists, a hex dump for other BLOBs, and readings such as
  hexadecimal, Unix and Julian dates, ISO dates, and links. Below that are all of the row's
  values; click one to focus it. Press ← and → to move the focused cell, and Esc to clear the
  selection. Return and double-click always show the cell, in the Selection pane; ⌃⌘I opens the
  pane you used last.
- **Keyboard**: The arrow keys move the selection and the focused cell. Type the start of a value
  to jump to the next row whose focused column (or sort column, if no cell is focused) begins
  with it. Type-select searches only the rows already loaded near where you've scrolled, up to
  about 24,000. Every cell, the structure tables, and the inspector have VoiceOver labels; see
  [Accessibility](docs/spike-results.md#accessibility) for what has and hasn't been checked.
- **Tabs**: Choose File > Open in New Tab… (⌘T), or click + in the tab bar, to open a database as
  a tab in the current window. Window > Merge All Windows combines windows. A database opens as
  you left it, with the same table or query, sort, filter, focused cell, sidebar, and inspector.
  Its queries stay with it if you rename or move it. The File menu omits document commands that don't apply to a read-only viewer (New,
  Save, Duplicate, Rename, Move To, and Revert To); Share is still available.
- **Diagram** (⌘3) draws every table and the foreign keys between them, placing each table to the
  right of the tables it refers to, starting at the selected table. Click a table to select it,
  double-click it to show its rows, or hover over it to highlight its keys. Keys Only hides the
  other columns in large schemas. To zoom, pinch or press ⌘=, ⌘-, or ⌘0.
- **Jump To** (⌘K) finds any table, view, or column from a few of its letters. Type `orders.tot`
  to narrow the columns to one table. Choosing a column selects a row and focuses that column.
- **Foreign keys**: An arrow after a column's name marks a foreign key. To show the row a value
  refers to, hover over the value and click the arrow, Command-click the value, Control-click it
  and choose Open Referenced Row, or click Open in the inspector (on iPhone, tap the row shown
  under the value). The inspector also previews that row, including its name or title when it has
  one, and tells you when no row matches. Keys compare exactly as SQLite stores them, so a text key
  such as `'00123'` finds its row. To move between places you've been, choose Go > Back (⌘[) or
  Go > Forward (⌘]), or click the arrows in the toolbar. The status bar shows which key brought you
  to the rows on screen.
- **Referenced By**: The inspector lists the foreign keys in other tables that refer to the
  focused row, how many rows refer to it through each key, and an arrow that shows those rows.
  Counts stop at 1,000. Tablet doesn't count rows in a large table that has no index for the key,
  because it would have to read the whole table.
- **Column statistics**: The inspector's Column pane describes the focused cell's column across
  the rows that match the filters: NULLs, distinct values, storage classes, the range and mean,
  text lengths, a histogram of the numbers, and the most common values, each with a button that
  filters to it. Tablet reads only the first million rows until you click Read All Rows.
- **Core Data and SwiftData stores** show their model: entity names instead of `ZLIBRARYITEM`,
  attribute names instead of `ZFIRSTNAME` (help tags show the SQL names, which still work in
  filters), `Z_ENT` values as entity names, dates as dates instead of seconds since 2001, and
  relationships as foreign keys that you can follow, see under Referenced By, and view in the
  diagram. The sidebar groups the tables into Entities, Join Tables, and System.
- **iOS Simulator databases**: The Simulators tab in the welcome window (or File > Open from
  Simulator…) lists the SQLite databases of the apps you've run in each simulator, with booted
  simulators first and app groups next to their apps. Tablet asks once for permission to read the
  simulator folder and remembers it.
- **Quick Look**: Select a database in Finder and press Space to see its tables, their row counts,
  and the first rows of a few tables, with Core Data names, without opening Tablet.
- **Compare databases**: Choose File > Compare With… to compare the open database with another
  file, such as a copy taken after a migration. Tablet lists the tables, columns, indexes, views,
  and triggers that were added, removed, or redefined. For each table, it shows the rows that were
  removed, added, or changed, matched by primary key, with changed values side by side. Values
  stored differently, such as `1` and `'1'`, count as changed.
- **Copy** (⌘C) copies the selected rows, with every value in full, as tab-separated text that
  pastes into Numbers or Excel. Edit > Copy with Column Names (⌥⌘C) adds a header row, Copy as
  JSON copies typed JSON, and Copy Cell Value (⇧⌘C) copies the focused cell. Control-click a row
  for the same commands. You can copy up to 100,000 rows at a time; export larger selections.
- **Queries**: To open a SQL editor with syntax highlighting, choose Query > New Query (⌥⌘N),
  click New Query in the sidebar, or choose New Query from a table's context menu. ⌘Return runs
  the selected text or the statement at the insertion point, so one query can hold several
  statements. Esc completes what fits at the insertion point: columns of the tables the statement
  reads, the next clause, or a whole join from a foreign key, such as
  `JOIN customers ON customers.id = orders.customer_id`. Typing `orders.` or an alias such as `o.`
  suggests that table's columns. On iPhone and iPad, the same suggestions, with commas and
  operators, are in a bar above the keyboard. Query > Format (⌥⌘L) puts each clause on its own line
  and keywords in capitals. As you type, Tablet underlines what SQLite won't accept, says why, and
  can often fix it for you. Results appear in the same grid as tables, so
  sorting, filters, copying, export, the inspector, and foreign keys all work on them. You can
  even follow a column that comes straight from a foreign key (`o.customer_id AS buyer`). Only
  statements that read can run: `SELECT`, `WITH`, `VALUES`, `EXPLAIN`, and pragmas that return
  information, such as `PRAGMA table_info(orders)`. Tablet saves each database's queries, and a
  History menu of the statements you've run, in its own storage, never in the database.
  Control-click a query to rename, duplicate, or delete it. For details, see
  [0006](docs/decisions/0006-sql-queries.md).
- **Apple Intelligence** writes SQL from a description. In a new query, type what you want to see,
  such as "revenue by author", and press Return. Tablet puts the SQL in the editor for you to check
  and run; describe a change, such as "only 2024", to adjust it. It can get things wrong, most often
  with totals and averages. In the filter field, type a phrase such as "over 500 pages, cheapest
  first" and choose Filter by. The Apple Intelligence menu can also explain a query. All of this
  runs on your device. For details, see [0020](docs/decisions/0020-apple-intelligence.md).
- **Changes** that another app makes to an open database appear within about a second. Tablet
  reloads the rows on screen in place, keeping the sort, filter, selection, and scroll position,
  and shows new or dropped tables and columns. "Updated" appears briefly in the status bar. You
  can turn this off in Settings. For details, see [0007](docs/decisions/0007-live-changes.md).
- **AI assistants** such as Claude Code, Codex, and VS Code can read the databases open in Tablet
  over the Model Context Protocol. In Settings > MCP Server, turn on "Let AI assistants read open
  databases", then copy the configuration (or the `claude mcp add` command) into the assistant.
  Assistants can list and describe tables, run read-only queries, see the rows you've selected,
  and show a table, filter, or query in your window. The server listens only on `127.0.0.1` and
  requires the access token in that configuration. For details, see
  [0008](docs/decisions/0008-mcp-server.md).
- **Export**: Choose File > Export Rows to save the current table, view, or query result as CSV,
  TSV, or JSON, with its filter and sort and every value in full. Export runs in the background,
  with progress and a Stop button in the status bar; a million rows take about 1.5 seconds. NULL
  becomes an empty field, and an empty string becomes `""`. BLOBs are hex in CSV and TSV, and
  base64 in JSON. For details, see [0005](docs/decisions/0005-copy-and-export.md).

## Shortcuts, Siri, and Spotlight

Tablet remembers the last 50 databases you opened, so the Shortcuts app and Siri can use them
without a window. Each action opens the file read-only.

- **Count Rows**, **Export Table** (CSV, TSV, or JSON), **Run SQL**, **Run Saved Query**, and
  **Get Database Schema** run in the background and show the first rows of the result.
- **Ask About Database** answers a question such as "Which five customers spent the most?" by
  writing a SQL query with Apple Intelligence's on-device model. It shows the query with the rows,
  and nothing leaves your device.
- **Open Database** and **Show Table** bring the database to the front. On the Mac they open it
  if it isn't already open. On iPhone, iPad, and Apple Vision Pro, open the database in Tablet
  first.
- App Shortcuts work without setup: say "Ask Tablet a question" or "How many rows are in orders
  in Tablet". On the Mac, Spotlight finds your databases and tables.

For details, see [0018](docs/decisions/0018-app-intents.md).

## iPhone, iPad, and Apple Vision Pro

Tablet opens databases from Files, iCloud Drive, and other apps, and reads each file in place
rather than a copy. To try it without a file of your own, tap Open Sample Database. Everything in
[Browsing](#browsing) works the same way except iOS Simulator databases and the MCP server, which
are Mac only. Commands are in the More menu, and on iPad also in the menu bar with their keyboard
shortcuts. Settings are in the More menu too. On iPhone the inspector covers the rows, so it has
buttons for the previous and next row.

When you open a single file, iOS grants access to that file only. A database in WAL mode also
needs the `-wal` and `-shm` files next to it, so without them Tablet shows a snapshot that may be
missing recent changes. To fix this, add the folder under Folder Access in Settings. For
details, see [0017](docs/decisions/0017-iphone-ipad-and-vision-pro.md).

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| ⌘O | Open a database |
| ⌘T | Open a database in a new tab of this window |
| ⇧⌘1 | Show the welcome window (recent databases) |
| ⌘1 / ⌘2 / ⌘3 | Show the table's data, its structure, or the diagram |
| ⌃⌘S | Show or hide the sidebar |
| ⌃⌘I | Show or hide the inspector |
| ⌘K | Jump to a table, view, or column |
| ⌘F | Filter rows (Return keeps a filter as a token) |
| ⌥⌘N | New query |
| ⌘Return | Run the selected text or the statement at the insertion point |
| Esc (in a query) | Complete a name, clause, or join |
| ⌥⌘L | Format the query |
| ⌘. | Stop a running query, sort, or filter, and return to the previous rows |
| ⌘[ | Go back, for example after following a foreign key |
| ⌘] | Go forward |
| Double-click | Show the cell in the inspector, opening the inspector if it's closed |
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

## Privacy

Nothing from your databases leaves your device unless you share it. Published builds send usage data,
such as which features people use, with your app and system versions, device model, language, region,
and time zone. It never includes your databases, their names, or your queries. To turn it off, use
**Share usage data** in Settings. Builds you make from source send nothing.
[docs/decisions/0019-usage-data.md](docs/decisions/0019-usage-data.md) lists everything Tablet sends,
and the [privacy policy](https://ajevans.dev/tablet/privacy/) says how it's handled.

## Requirements

- macOS 27 on Apple silicon, or iOS 27, iPadOS 27, or visionOS 27.
- **Xcode 27.0 or later** to build. The project uses Xcode's JSON project format
  (`Tablet.xcodeproj/project.xcproj`), which Xcode 27.0, 27.1, and 27.3 all open and build.
- **Xcode 27.3 or later** to edit or reformat the project file. Only 27.3 ships
  `xcprojformatter`, and 27.2 is the first version that writes the JSON format by default.
  While 27.3 is in beta you can use it without changing `xcode-select`:

  ```sh
  export DEVELOPER_DIR=/Applications/Xcode-27.3.0-Beta.2.app/Contents/Developer
  ```

You don't need an Apple Developer account. Builds are signed ad hoc ("Sign to Run Locally") and
keep the App Sandbox and hardened runtime, so you run what ships.

## Build, run, and test

```sh
# App (Release build in .build/DerivedData/Build/Products/Release/Tablet.app)
xcodebuild -project Tablet.xcodeproj -scheme Tablet -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath .build/DerivedData build

# iPhone and iPad, or Apple Vision Pro: pass a simulator, or a generic device without signing
xcodebuild -project Tablet.xcodeproj -scheme Tablet \
    -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath .build/DerivedData build
xcodebuild -project Tablet.xcodeproj -scheme Tablet -configuration Release \
    -destination 'generic/platform=visionOS' -derivedDataPath .build/DerivedData \
    CODE_SIGNING_ALLOWED=NO build

# The Siri AI developer preview's actions, off in releases (see docs/decisions/0018)
xcodebuild -project Tablet.xcodeproj -scheme Tablet -destination 'platform=macOS' \
    -derivedDataPath .build/DerivedData TABLET_SWIFT_CONDITIONS=SIRI_AI_PREVIEW build

# Engine tests (GRDB only, no UI)
(cd SQLiteCore && swift test)

# Check that project.xcproj is in canonical form (needs Xcode 27.3+)
Scripts/check-project-format.sh

# Format Swift sources with swift-format (ships with Xcode); --lint checks without writing
Scripts/format.sh

# Write the odd-case test corpus to Corpus/ to open in the app (the tests generate their own)
Scripts/generate-corpus.sh
```

CI runs the format checks, the engine tests, and Release builds for each platform on every push
and pull request; see [docs/ci.md](docs/ci.md).

Or open `Tablet.xcodeproj` in Xcode and run the **Tablet** scheme.

## Layout

| Path | What's there |
|---|---|
| `Tablet/` | The app for every platform: `App/`, `Document/` (document API adoption), `Model/`, `Grid/` (the `NSTableView` grid, and the `UICollectionView` grid in `+UIKit` files), `Views/` (SwiftUI), `Intelligence/` (Apple Intelligence), `Intents/` (Shortcuts, Siri, and Spotlight), `Platform/` (AppKit and UIKit differences), and `MCP/` (the windows the MCP server sees, and its settings). This is a synchronized folder, so new files don't touch the project file. |
| `Tablet/AppIcon.icon` | The app icon in Icon Composer's format: a white glass tablet with the asterisk of `SELECT *` cut through it, over a violet field that matches the accent color. The tablet is one SVG layer, and Dark has its own field. Open it in Icon Composer (it ships with Xcode) to edit; the system derives the clear and tinted styles. `docs/images/` has rendered copies for this page. |
| `TabletQuickLook/` | The Quick Look preview extension embedded in the app. It renders SQLiteCore's `DatabasePreview` as HTML. |
| `SQLiteCore/` | Swift package with the database engine: read-only opening, schema introspection, keyset paging, and cancellation. Depends only on GRDB, so App Intents and extensions can reuse it. Its `TabletMCP` target is the MCP server (tools and a loopback HTTP server), built on the official MCP Swift SDK. |
| `Config/` | Build settings as `.xcconfig` files (the version is in `Project.xcconfig`), the Info.plists (document types and the Quick Look extension), and export options. |
| `Scripts/` | Project-format check, formatter, and test-corpus generator; `Scripts/release/` builds, signs, notarizes and packages releases. |
| `Packaging/` | The Homebrew cask template the release workflow fills in. |
| `Perf/` | Fixture generator, benchmark harness, and the performance check. |
| `Probes/` | Throwaway experiments kept as evidence for the spike report. |
| `docs/` | Spike results, CI and release notes, decision records, and images for this page. |
| `.github/` | The CI workflow, and issue and pull request templates. |

Build settings live in `Config/*.xcconfig` rather than in the project file, so changes are
reviewable as plain text.

## Signing for distribution

Releases are built by the Release workflow: pushing a `vX.Y.Z` tag that matches
`MARKETING_VERSION` builds the sandboxed target, signs it with Developer ID, notarizes it, and
creates a draft GitHub release; publishing the draft updates the Homebrew cask. One-time setup,
cutting a release, dry runs, and building a signed copy locally with `Scripts/release/` are in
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

Run the check before merging changes to opening, paging, cell formatting, or the grid. It isn't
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
log show --last 5m --predicate 'subsystem == "us.atlasapps.apps.tablet"' --style compact | grep TABLET_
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
`-TabletSidecarAccess NO`, `-TabletDenySidecars YES` (blocks a WAL database's `-wal` and `-shm`
files outside a granted folder, as an iPhone does but the Simulator doesn't),
`-TabletFallbackToImmutable NO` and `-TabletQuitWhenDone YES`. For screenshots:
`-TabletOpenSample YES`, `-TabletShow structure|diagram|inspector`, `-TabletFocus "<row> <column>"`,
`-TabletQuery "<SQL>"`, `-TabletQueryName "<name>"`, `-TabletDescribe "<words>"`, and
`-TabletDescribeChange "<words>"`.
