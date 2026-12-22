# Week-one spike results

What the spike set out to prove: a sandboxed, document-based macOS 27 app can open huge SQLite
databases read-only in under a second and scroll a million rows without hitches, with a
virtualized `NSTableView` grid and type-aware cells on top of a GRDB engine.

**Short version:** both budgets are met in Release builds on 60 Hz with large margins, and the
database work is a small fraction of them. The SwiftUI document API fits a *viewer* well, but its
write path (safe-save to a temporary file, then replace) is incompatible with editing SQLite in
place, so editing should bypass `DocumentWriter`. WAL databases work in the sandbox when the app
coordinates access to their sidecars with file presenters.

Measured on an Apple M5 Max (18 cores, 64 GB) running macOS 27.3 (26C5047e). Built with
Xcode 27.3 Beta 2, Release configuration, ad-hoc signed with the App Sandbox and hardened runtime
on, displayed on a 60 Hz external display. The machine was shared with other work, so there's
some background noise.

## Budget 1: open a 10 GB database in under 1 s ✅

`swift Perf/bench.swift open …` launches a fresh app instance per run and reads the
`TABLET_FIRST_ROWS` log line. "Launch → rows" runs from the kernel's process start time to the
first configured grid cell with data. "Reader" is the `DocumentReader.read` work: header, connect,
schema, row estimate and the first 256-row page. `--cold` evicts the database from the page cache
before each run. Eviction was verified: random 4 KB reads went from 6.9 µs to 78 µs, the same as
a fresh APFS clone.

| Database | Page cache | Launch → rows (median / worst) | Document → rows | Reader |
|---|---|---|---|---|
| `large.sqlite` 10.35 GB, `attachments` (2M rows × 4 KB BLOBs) | cold, 5 runs | **491 ms** / 532 ms | 226 ms | 10.4 ms |
| `large.sqlite` 10.35 GB, `attachments` | warm, 5 runs | 504 ms / 582 ms | 222 ms | 3.8 ms |
| `large.sqlite` 10.35 GB, `readings` (30M rows) | cold, 3 runs | 494 ms / 534 ms | 225 ms | 2.1 ms |
| `million.sqlite` 431 MB, `events` (1M rows) | cold, 5 runs | 521 ms / 565 ms | 248 ms | 4.5 ms |

- **Open cost doesn't depend on file size.** The reader never loads the file. It reads the
  100-byte header and opens a read-only `DatabaseQueue` on the URL. Row counts are estimated from
  the rowid range (two `SEARCH`es), never `COUNT(*)`, and each page is a keyset query
  (`WHERE rowid > ? ORDER BY rowid LIMIT 256`).
- **The time goes to app launch and SwiftUI window creation.** Roughly 270 ms is process start →
  document created, and roughly 220 ms is document → first rows. Of that second part, at most
  12 ms is database work; the rest is the main thread building the `NavigationSplitView`,
  toolbar and inspector. Fetching and formatting the first page *inside* the reader, so the
  window's first frame already has rows, removed two main-thread hops worth about 100 ms each.
- **Background work:** a lazy anchor scan maps row positions to rowids for exact scrolling. It
  takes 125 ms on 1M rows and 630–740 ms on 30M rows, off the main thread. Rows show as "≈"
  until it finishes.
- Not measured: a cold *app* launch (first launch after boot, with the app binary not cached).

## Budget 2: no scroll hitches on a million rows ✅ (with caveats)

`swift Perf/bench.swift scroll …` drives the grid from a `CADisplayLink` at a constant speed and
counts frames that arrive more than 1.5× late. The hitch-time ratio is lateness in ms per second
of scrolling; Apple's guidance is < 5 good, 5–10 noticeable, > 10 critical. The `events` table
has mixed types and text, BLOB and NULL columns.

| Run (1M-row `events`, 60 Hz) | Hitches | Hitch time | Notes |
|---|---|---|---|
| 6,000 pt/s, five 8 s runs | 0–1 per run | 0–2.08 ms/s | ~270 rows/s; a fast flick |
| 20,000 pt/s, two runs | 0 | 0 ms/s | ~900 rows/s |
| 60,000 pt/s, two runs | 1 per run | 2.08–2.78 ms/s | ~2,700 rows/s |
| 20,000 pt/s, 20 s (app / Instruments) | 2 / 1 | 1.67 / 0.83 ms/s | Instruments' Animation Hitches template confirms |
| 6,000 pt/s + random jump every 0.25 s, 3 runs | 0, 0, 2 | 0–4.17 ms/s | Models scroller-thumb drags; after each jump, cells show a loading placeholder for about one frame |
| 30M-row `readings`, 6,000 and 20,000 pt/s, and jumps | 0 | 0 ms/s | |

- The isolated single-frame hitches don't line up with page loads: the logged hitch times
  fall between page applies. Instruments saw them at different times from the in-app counter,
  which suggests system noise, but that isn't proven.
- Linear scrolling never showed a loading placeholder at any speed. Page query: 0.7–0.8 ms. Formatting 256 rows: 0.8–1.9 ms. Request → applied: P50 9–10 ms,
  dominated by the hop back to the main actor. Prefetching ±1 page keeps linear scrolling free of
  placeholders.
- **What made it work.** The first version used an `NSTextField` per cell and measured
  26.5 ms/s at 6k pt/s and 124.7 ms/s at 20k pt/s. The fixes:
  - Custom-drawn `NSTableCellView`s with no subviews, drawing cached `CTLine`s (accessibility
    values are set explicitly).
  - Row views with `canDrawSubviewsIntoLayer`, so each row is one layer.
  - Lazy typesetting on first draw. `CTLineCreateWithAttributedString` costs about 11 µs per line
    and Core Text serializes it across threads (8 threads: 29 ms vs 26 ms serial), so typesetting
    in the background bought nothing.
  - Text previews capped at 160 characters in the cell (512 from the engine).

## Engine (`SQLiteCore`)

- A read-only `DatabaseQueue`, never `DatabasePool`, which would switch the file to WAL. A test
  checks that opening and browsing leave the file's bytes and modification date unchanged.
- Keyset paging by rowid, by `WITHOUT ROWID` primary key, or by `(sort column, key)`. Views
  have no key, so they page with `OFFSET`. User SQL is never wrapped as a subquery. Identifiers are quoted by our own `SQLIdentifier`, because
  GRDB 7.12.1's `quotedDatabaseIdentifier` doesn't escape embedded `"`. Values are always bound.
- Each cell keeps its storage class (`DatabaseValue`). Text is truncated in SQL (`substr`), and
  BLOBs over 64 KB come back as their `length()` only, so a page never loads big values.
- Queries are cancellable: cancelling the Swift task calls `sqlite3_interrupt` (tested).
- **Bug found:** `SELECT min(rowid), max(rowid) FROM t` does a full `SCAN` (26 ms on 1M rows).
  Two scalar subqueries do two `SEARCH`es. A test asserts the query plan.
- 18 tests: paging, quoting, storage classes, open modes, WAL visibility, cancellation and query
  plans. Run with `(cd SQLiteCore && swift test)`.

## Document API fit

Tablet uses `DocumentGroup(viewer:makeReadableDocument:)` with a `ReadableDocument` whose reader
returns an opened connection, not file contents.

**What fits well for browsing:**
- SwiftUI provides the open panel, Open Recent, window restoration and coordinated access to the
  URL, with no NSDocument code.
- The reader is `@concurrent` and receives a URL, so it costs the same for 10 KB as for 10 GB.
- State restoration reopens WAL databases with full sidecar access (verified).
- A viewer never becomes "edited", so there are no save prompts.

**Gaps found on 27.3 Beta 2:**
1. An error thrown from `DocumentReader.read` is silently dropped: the window stays empty
   ("Opening…") forever, and the file is still added to Open Recent. Tablet works around this by
   never throwing and returning `.failed(OpenFailure)`, which the window shows as a
   `ContentUnavailableView`. Worth a Feedback report.
2. In `makeDocument` / `makeReadableDocument`, `configuration.fileURL` is `nil` even when
   opening an existing file. It's filled in before `read`, so read the URL in the reader.
3. `DocumentCreationSource` and `NewDocumentButton(source:)` are unavailable on macOS.

**Write path:** checked with a throwaway editor app in
[`Probes/DocumentWriteProbe`](../Probes/DocumentWriteProbe/ProbeApp.swift). Its findings show
that editing SQLite fights the model:
- On macOS the API is backed by an `NSDocument` subclass (`URLPlatformDocument`,
  `autosavesInPlace == true`).
- **Save is a safe-save.** `DocumentWriter.write(snapshot:to:)` received a temporary sibling URL
  (`test.tabletprobe.sb-42354452-AK4Ame`), not the document's URL. The framework then replaced
  the original: its inode changed from 321173625 to 321173853. For SQLite this would mean:
  - the writer has to produce a *whole new database file* on every save (`VACUUM INTO` or the
    backup API), which is O(file size), so minutes for 10 GB;
  - any open connection is left on the unlinked old inode;
  - the `-wal`/`-shm` files no longer match the new file.
- Changing model state doesn't mark the document edited; only undo registration does. The
  opened document showed `edited` some time after an undo registration (by the 20 s check, not
  at 1 s). An untitled document with an undo registration still wasn't `edited` after 20 s.
  There was no autosave within 20 s in either case.
- Launching the editor app with no document shows the open panel with a **New Document**
  button. `makeDocument` then gets `fileURL == nil`, and `read` isn't called.

**Recommendation:** keep the viewer document permanently, for open, recents, restoration and file
access. When editing arrives, don't route it through `DocumentWriter`. Write through GRDB
transactions on the user-selected URL, coordinated with `NSFileCoordinator` (each commit *is* the
save), and implement undo as inverse statements or savepoints. If that needs document-level
behavior SwiftUI can't provide, fall back to a custom `NSDocument` subclass that saves in place
(overriding `writeSafely`). No fallback was prototyped, because browsing doesn't fight the model
and editing is out of scope.

## Sandbox and WAL sidecars

Setup:
- The App Sandbox is on, with user-selected read-write file access.
- Info.plist declares the sidecar extensions (`-wal`, `-shm`, `-journal` for
  `.sqlite`/`.sqlite3`/`.db`/`.db3`/`.s3db`/`.sl3`) as a `CFBundleDocumentTypes` entry with
  `NSIsRelatedItemType`.
- Before opening, `SQLiteCore` registers an `NSFilePresenter` per sidecar, with the database as
  its `primaryPresentedItemURL`, and coordinates an access to each sidecar.

Fixtures from `Perf/generate.sh` have 100 rows in the main file and 50 more only in the `-wal`.

| Case | Result |
|---|---|
| WAL `.sqlite` via the **real open panel** (File ▸ Open…) | ✅ read-only, 150 rows; `-wal`/`-shm` granted read-write |
| WAL `.sqlite` via Finder / Launch Services | ✅ 150 rows |
| WAL `.sqlite` restored at relaunch | ✅ "Read-only", not "snapshot" |
| `-shm` missing | ✅ 150 rows; SQLite **creates** the `-shm` next to the database |
| Undeclared extension (`.tabletdata`) and no extension | ✅ with presenters, ❌ without (SQLite error 23, "authorization denied") |
| Without presenters (`-TabletSidecarAccess NO`) | ❌ error 23 → falls back to `immutable=1`: 100 rows, with a yellow "may be out of date" banner |
| Same, fallback disabled | Error screen explaining the failure |
| Control: app copy **without** the `NSIsRelatedItemType` entry, with presenters | ✅ still works |
| Rollback-journal database | ✅ no sidecars needed |
| WAL-mode database with no sidecars on disk | `readOnly` fails with error 14 even **outside** the sandbox → `immutable=1`, which is accurate here because nothing is in a WAL |

- **`immutable=1` ignores WAL content:** 100 rows instead of 150, in the app and in the engine
  tests. It also skips locking and change detection. Tablet uses it only as a labelled fallback
  or when requested (`-TabletOpenMode immutable`).
- **Undocumented:** presenters granted sibling access even without the related-item declaration
  and for undeclared extensions, which contradicts the documentation. Keep the declaration, don't
  rely on the looser behavior, and re-test on each OS release.
- A read-only open can still create a `-shm` file (and a `-wal` for some writers) next to the
  database. The database file itself is never modified.
- Not tested: App Store review of the related-item entitlement usage, and a notarized Developer ID
  build (no signing identity on this machine). Both use the same entitlements.

## Xcode JSON project format

The user asked for Xcode's JSON project format, so the project uses it.

- `Tablet.xcodeproj/project.xcproj` was hand-written against the open-source schema
  (github.com/apple/xcode-project-format) and canonicalized with Xcode 27.3's
  `xcprojformatter --update`. It's 59 lines.
- It contains only:
  - synchronized folders for `Tablet/` and `Config/`;
  - the local `SQLiteCore` package;
  - one target;
  - xcconfig references.
- Adding source files never touches the project file. Build settings live in `Config/*.xcconfig`.
- **Compatibility:** `xcodebuild -list` and builds succeed with Xcode **27.3 Beta 2, 27.1 RC and
  27.0 RC**. The final code was re-verified on 27.3 (Release) and 27.1 (Debug); 27.0 RC was
  checked on an earlier revision. So 27.1 reads it, even with `"last-upgrade": "27.3"` in the
  file. Opening it in the 27.1 *IDE* wasn't tried, only `xcodebuild`.
- `xcprojformatter` exists only in 27.3. `Scripts/check-project-format.sh` diffs the file against
  the formatter's output. It passes on 27.3, fails clearly on older Xcodes, and catches a
  deliberately mis-indented line.
- **Gotcha:** don't add a folder reference to a local package's directory. A folder reference to
  `SQLiteCore/` exposed `.build/checkouts` in the navigator; the package reference alone is enough.

## Accessibility

*Added in Phase 2.* The grid draws its own cells, so each cell sets an explicit accessibility
label ("Row 19", "True", "Empty text", "Binary data, PNG · 80 bytes", and so on). Everything else
uses standard SwiftUI and AppKit controls.

What was checked: the accessibility tree of the Data tab, the Structure tab, the inspector and
the ⌘K palette, read through the macOS Accessibility API (the same tree VoiceOver walks), plus
keyboard use with the arrow keys, Return, Esc and type-select. That review led to these fixes:

- Structure tables read one sentence per row ("id, INTEGER, PRIMARY KEY") instead of loose
  words, and section headings include their count ("Columns, 9").
- Decorative symbols are hidden (storage-class and type icons in the inspector, the palette's
  magnifying glass). The inspector's value list is labeled "Values", the primary-key symbol
  reads "Primary key", and the palette's field reads "Jump to".
- The inspector ignores a row or value load that finishes after the focus has moved on, so a
  slow read can't show an earlier row under the current row's header (seen once, not reproduced).

Not verified: real use with VoiceOver, an Accessibility Inspector audit (its window couldn't be
driven from the test tooling), and XCTest accessibility audits (the project has no UI test target
yet). The palette skips its animation under Reduce Motion and darkens its backdrop more under
Increase Contrast, and the glass chrome relies on the system for Reduce Transparency, but none of
the three settings was turned on and looked at. The only unlabeled elements left are the scroll
bars' arrow buttons, which AppKit provides.

*Phase 2 polish:* an accessibility client that read the whole grid made Tablet hang on large
tables, because `NSTableView` builds an element for every row whenever a client copies its
`AXRows`, `AXChildren`, `AXSelectedRows` (after Select All) or a column's `AXRows`. One `AXRows`
copy took 1.4 s on the 1M-row `events` table and 129 s on the 30M-row `readings` table, with the
main thread blocked throughout. A walk of the whole tree that copies every attribute (as
automation tools do) reached 50,000 elements after 185 s on `events` and was still going.

Above 10,000 rows the grid now gives those lists only the rows on screen, in both the
accessibility protocol and the older attribute API, which AppKit also reads. That includes the
columns' `AXRows`, through a `GridTableColumn` subclass. `AXRowCount` reports the real total,
and fetching a range of rows by index (`AXUIElementCopyAttributeValues`) still reaches any row,
as AppKit answers those without building the rest. On `readings`, every list copy now takes
under 1 ms, and the full walk takes 0.7 s (633 elements). Moving the selection with the arrow
keys scrolls, and the rows reported follow it: after 40 presses of ↓ on `events`,
`AXSelectedRows` is row 41 and the visible rows are 7 to 41. Tables of up to 10,000 rows keep
AppKit's behavior. Not verified with VoiceOver itself.

## Risks and recommended changes to the plan

1. **120 Hz is untested.** All hitch numbers are at 60 Hz, and ProMotion halves the frame budget
   to 8.3 ms. Re-run `bench.swift scroll` on a ProMotion display before calling budget 2 done.
   *Phase 2 polish: measured on the built-in 120 Hz display (the only one connected), quiet
   harness, 1-min load about 4. `Perf/check.sh` at the polish branch's head: 3.13 ms/s median at
   6,000 pt/s (pass) and 5.21 ms/s at 20,000 pt/s (fail, by a fraction of a frame). The Phase 2
   head (7429cc3) measured 3.12 and 7.84 ms/s in interleaved runs, so this is the 120 Hz budget,
   not a regression: at 120 Hz one late frame per 8 s run is 1.04 ms/s, and runs vary by 1–2 ms/s.
   Still to do: find what the remaining 120 Hz hitches at 20,000 pt/s are (a Time Profiler or
   Animation Hitches trace), and decide whether budget 2 should be stated per refresh rate.*
2. **Sorting by an unindexed column costs one full scan per page:** 107 ms per page on 1M rows,
   so roughly 3 s per page on 30M, against 0.1 ms indexed. The status bar warns about it today.
   Next step: build a sorted rowid snapshot in the background, or cap sorting on large unindexed
   tables. *Phase 2: done. Sorted and filtered rowid tables of up to 8M rows page through a
   rowid snapshot built in the background (0.4–0.6 s on 1M rows); see
   [decision 0004](decisions/0004-queryspec-and-snapshot-paging.md).*
3. **Random jumps show placeholders for about one frame** (P50 9 ms per page, mostly the
   main-actor hop). Consider fetching small pages synchronously when the query plan is a
   `SEARCH`, or trimming the hop. *Phase 2: loading cells are now blank rather than skeleton
   bars, so a long jump shows empty cells beside the pinned row numbers for about one frame.
   Fetching on the main thread would block it for the page query (about 1 ms) plus formatting
   (1–2 ms) on every jump, so it stays asynchronous.*
4. **Grid gaps for the next milestone:**
   - the row-number gutter scrolls away horizontally (`NSTableView` has no frozen columns);
     *Phase 2: done. `RowGutterView` floats over the first column and draws the numbers in
     32-row `CALayer` tiles. NSView tiles didn't work: AppKit's floating-subview container
     redraws the newly exposed strip of each tile on every frame, and a view as tall as the
     table (22M points) draws but never updates on screen. The empty row-number cells still
     need a `draw(_:)` override, or AppKit stops flattening each row into one layer and every
     cell gets its own, which made each long jump about 5 ms slower;*
   - copy and export aren't implemented (the earlier copy action would have copied truncated
     text); *Phase 2: done, see [decision 0005](decisions/0005-copy-and-export.md);*
   - column widths aren't remembered; *Phase 2 polish: done. Widths set by dragging are kept per
     table in the app's user defaults, keyed by a digest of the file path and table name;*
   - there's no cell detail popover for long text or BLOBs. *Phase 2: the inspector shows the
     focused cell in full.*
5. **Document API is in beta.** File the swallowed-reader-error issue, and keep the
   value-returning workaround until it's fixed.
6. **Sidecar access relies partly on undocumented behavior,** as noted in the sandbox section.
   Validate with App Store review early.
7. **Launch time is mostly SwiftUI window creation** (about 220 ms on the main thread). There's
   headroom today, but watch it as the inspector, toolbar and sidebar grow.
8. Add CI on Xcode 27.3 that runs `swift test`, `Scripts/check-project-format.sh` and an app build.

## Reproducing

```sh
export DEVELOPER_DIR=/Applications/Xcode-27.3.0-Beta.2.app/Contents/Developer
xcodebuild -project Tablet.xcodeproj -scheme Tablet -configuration Release -derivedDataPath .build/DerivedData build
Perf/generate.sh large
APP=.build/DerivedData/Build/Products/Release/Tablet.app
swift Perf/bench.swift open   $APP Perf/Fixtures/large.sqlite --runs 5 --cold
swift Perf/bench.swift open   $APP Perf/Fixtures/large.sqlite --runs 3 --cold --table readings
swift Perf/bench.swift scroll $APP Perf/Fixtures/million.sqlite --table events --seconds 8
swift Perf/bench.swift scroll $APP Perf/Fixtures/million.sqlite --table events --speeds 6000 --seconds 8 --jump 0.25
Probes/DocumentWriteProbe/build.sh
```

Sandbox cases use the launch arguments listed in the README, for example
`open -n -a $APP Perf/Fixtures/sidecars/wal.sqlite --args -TabletSidecarAccess NO`.
