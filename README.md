# Tablet

A native macOS SQLite browser. Open source under the [MIT License](LICENSE).

Tablet opens databases of any size read-only, browses tables in a virtualized AppKit grid
that keeps each value's SQLite storage class visible (numbers, text, NULL, BLOBs), and runs
in the App Sandbox. It's built with SwiftUI's 2027 document API, `NSTableView`, and
[GRDB](https://github.com/groue/GRDB.swift).

> **Status:** Phase 2, the read-only browser. Browsing only: no SQL editor and no editing yet. Spike
> measurements and findings are in [docs/spike-results.md](docs/spike-results.md), and engine
> decisions in [docs/decisions](docs/decisions/README.md). To help, start with
> [CONTRIBUTING.md](CONTRIBUTING.md).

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
- **Structure** (⌘2, or the Data/Structure switch in the toolbar) lists columns with their
  declared types and constraints, indexes, foreign keys (click one to open the referenced
  table), triggers and the table's `CREATE` statement. Virtual tables that need a SQLite module
  macOS doesn't include, such as sqlite-vec's `vec0`, open here with a note naming the module.
- **Inspector** (⌃⌘I, or Return on a selected row) shows the focused cell in full: its storage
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
- **Jump To** (⌘K) finds any table, view or column by a few of its letters. Type `orders.tot` to
  narrow columns to a table; choosing a column selects a row and focuses that column.
- **Foreign keys**: ⌘-click a foreign-key cell, or use Open in the inspector, to show the row it
  refers to. Go ▸ Back (⌘[) returns to where you were.
- **Copy** (⌘C) copies the selected rows as tab-separated text that pastes into Numbers or Excel,
  with every value in full. Edit ▸ Copy with Column Names (⌥⌘C) adds a header line, Copy as JSON
  gives typed JSON, and Copy Cell Value (⇧⌘C) copies the focused cell. Right-click a row for the
  same commands. Up to 100,000 rows at a time; export larger selections.
- **Export** with File ▸ Export Rows: CSV, TSV or JSON of the current table or view, with its
  filter and sort, every row in full. It runs in the background with progress and Stop in the
  status bar (a million rows take about 1.5 s). NULL is an empty field and an empty string is
  `""`; BLOBs are hex in CSV and TSV and base64 in JSON. Details are in
  [0005](docs/decisions/0005-copy-and-export.md).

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
| `Tablet/` | The app: `App/`, `Document/` (document API adoption), `Model/`, `Grid/` (the `NSTableView` grid), `Views/` (SwiftUI). This is a synchronized folder, so new files don't touch the project file. |
| `Tablet/AppIcon.icon` | The app icon in Icon Composer's layered format: a table sheet and a glass selected row over a green field, as SVG layers. Open it in Icon Composer (it ships with Xcode) to edit; the system derives the dark, clear and tinted styles from the layers. |
| `SQLiteCore/` | Swift package with the database engine: read-only opening, schema introspection, keyset paging, cancellation. Depends only on GRDB, so App Intents and extensions can reuse it. |
| `Config/` | Build settings as `.xcconfig` files, the Info.plist (document types) and export options. |
| `Scripts/` | Project-format check, formatter, test-corpus generator. |
| `Perf/` | Fixture generator, benchmark harness and the performance check. |
| `Probes/` | Throwaway experiments kept as evidence for the spike report. |
| `docs/` | Spike results, CI notes, decision records. |
| `.github/` | CI workflow, issue and pull request templates. |

Build settings live in `Config/*.xcconfig` rather than in the project file, so changes are
reviewable as plain text.

## Signing for distribution

The same sandboxed target produces both the Mac App Store and the Developer ID build. To sign
with your team, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` (gitignored)
and set `DEVELOPMENT_TEAM`, then archive and export with
`Config/ExportOptions-AppStore.plist` or `Config/ExportOptions-DeveloperID.plist`.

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
