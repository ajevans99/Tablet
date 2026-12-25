# Contributing to Tablet

Thanks for helping build a native SQLite browser for Mac, iPhone, iPad, and Apple Vision Pro.
This guide covers building, testing, the project-file and formatting rules, and where code lives.
By participating, you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md). Contributions
are released under the [MIT License](LICENSE).

## Set up

- A Mac with Apple silicon running **macOS 27**.
- **Xcode 27.3 or later** for the full workflow. Xcode 27.0 and later can build and test, but
  only 27.3 ships `xcprojformatter`, and CI formats with 27.3's `swift-format`. While 27.3 is in
  beta, select it per shell instead of changing `xcode-select`:

  ```sh
  export DEVELOPER_DIR=/Applications/Xcode-27.3.0-Beta.2.app/Contents/Developer
  ```

- To build for iPhone, iPad, or Apple Vision Pro, add the iOS or visionOS platform in Xcode >
  Settings > Components.
- **No Apple Developer account.** Builds are signed ad hoc and keep the App Sandbox and hardened
  runtime, so you run what ships. The Release workflow signs and notarizes releases; see
  [docs/release.md](docs/release.md).

There's nothing else to install. The scripts use only Xcode, `/bin/sh`, and the `sqlite3` that
comes with macOS.

## Build, test, and check

Run these before opening a pull request; CI runs the same steps ([docs/ci.md](docs/ci.md)).

```sh
# Engine tests: GRDB only, no UI, a few seconds
(cd SQLiteCore && swift test)

# The app, Release
xcodebuild -project Tablet.xcodeproj -scheme Tablet -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath .build/DerivedData build

# The app on iPhone and iPad, and Apple Vision Pro, as CI builds them
for platform in iOS visionOS; do
    xcodebuild -project Tablet.xcodeproj -scheme Tablet -configuration Release \
        -destination "generic/platform=$platform" -derivedDataPath .build/DerivedData \
        CODE_SIGNING_ALLOWED=NO build
done

# With the Siri AI developer preview's actions, which releases leave out
xcodebuild -project Tablet.xcodeproj -scheme Tablet -destination 'platform=macOS' \
    -derivedDataPath .build/DerivedData TABLET_SWIFT_CONDITIONS=SIRI_AI_PREVIEW build

# Formatting: rewrite in place, or check without changing files
Scripts/format.sh
Scripts/format.sh --lint

# The project file is in canonical form
Scripts/check-project-format.sh
```

Or open `Tablet.xcodeproj` in Xcode and run the **Tablet** scheme on My Mac, an iPhone or iPad
simulator, or the Apple Vision Pro simulator.

To add a Swift compilation condition to the app only, set `TABLET_SWIFT_CONDITIONS`. Setting
`SWIFT_ACTIVE_COMPILATION_CONDITIONS` on the command line also reaches the packages, and breaks
some of them.

### Tests

- Tests use Swift Testing and live in `SQLiteCore/Tests/SQLiteCoreTests`. The app target has no
  tests yet; put logic you want tested in `SQLiteCore`.
- Small cases build their own database with `Fixture`. Odd real-world files come from the
  **test corpus**: [`Scripts/generate-corpus.sh`](Scripts/generate-corpus.sh) writes small,
  deterministic databases (WAL, STRICT, `WITHOUT ROWID`, views, FTS5, generated columns, foreign
  keys, invalid UTF-8, UTF-16, Core Data, and empty, zero-byte, and corrupt files). The tests run it
  once per run into a temporary directory, so there's nothing to set up. The script leaves out
  fixtures that need a module your `sqlite3` lacks (macOS 27.0's has no FTS5 or R*Tree), and their
  tests are reported as skipped.
- To add a case, add it to the script (keep it deterministic, no `random()` or dates), then add a
  test in `CorpusTests.swift` for the behavior it shows. `everyRelationBrowsesOrFailsCleanlyAndNoFileChanges`
  browses every relation of every corpus file, so that test covers a new file right away.
- To look at the corpus in Tablet, run `Scripts/generate-corpus.sh`, which writes `Corpus/`
  (ignored by git).

### Performance

Changes to opening, paging, cell formatting, or the grid must keep both budgets: open a 10 GB
database in under a second, and no scroll hitches on a million rows. CI doesn't check them,
because they need a display. The check runs the app quietly in the background, so you can keep
using your Mac, though an idle Mac gives steadier numbers. Run:

```sh
Perf/check.sh           # about 2 minutes plus a one-time ~10 GB fixture
Perf/check.sh --quick   # skips the 10 GB file
```

Paste the summary into your pull request. See [Performance](README.md#performance) for details.

## Rules of the road

### The project file

- `Tablet.xcodeproj/project.xcproj` uses Xcode's JSON project format and must stay in the
  canonical form `xcprojformatter` writes. After Xcode changes it, run
  `xcrun xcprojformatter --update Tablet.xcodeproj`, and check with
  `Scripts/check-project-format.sh`.
- `Tablet/` and `Config/` are synchronized folders: adding, moving, or deleting files there doesn't
  touch the project file.
- Build settings go in `Config/*.xcconfig`, not in the project file, so they're reviewable as
  text.
- Don't add a folder reference to `SQLiteCore/`; the package reference is enough, and a folder
  reference exposes its `.build` directory in the navigator.

### Swift style

- Swift 6 language mode with complete strict concurrency. Don't silence concurrency diagnostics
  with `@unchecked Sendable` or `nonisolated(unsafe)` without a comment explaining why it's safe.
- Formatting is whatever `Scripts/format.sh` produces (swift-format, settings in
  `.swift-format`). It ships with Xcode, so there's nothing to install.
- The formatting-only commit is listed in `.git-blame-ignore-revs`. Locally, run
  `git config blame.ignoreRevsFile .git-blame-ignore-revs`.

### The engine

- Tablet opens user databases **read-only** and never changes them: no `DatabasePool` (it
  switches files to WAL), no writes, no `PRAGMA`s that persist.
- Build SQL only inside `SQLiteCore`. Quote identifiers with `String.sqlIdentifier`, never GRDB's
  `quotedDatabaseIdentifier`, and always bind values.
- Browse user databases with GRDB directly. Don't use SQLiteData or StructuredQueries for them:
  their schemas aren't known at compile time.
- Keep pages bounded: never load a whole table, a whole TEXT value, or a whole BLOB to show a cell.
- Throw `SQLiteCoreError` or `CancellationError` only, and keep the public API to what
  [docs/decisions](docs/decisions/README.md) lists. If your change alters a decision, update its
  record in the same pull request.

## Where code lives

| Path | What's there |
|---|---|
| `Tablet/App/` | App entry point, menus, About and Help, launch options, performance logging, and usage data |
| `Tablet/Document/` | SwiftUI document API adoption: reading a database without loading it |
| `Tablet/Model/` | Per-window session state, copying, exporting, and Core Data names |
| `Tablet/Grid/` | The grid: `NSTableView` on the Mac, `UICollectionView` in the `+UIKit` files, their shared model, custom-drawn cells, and scroll benchmark |
| `Tablet/Views/` | SwiftUI windows (document, welcome, and Settings), sidebar, structure, and diagram |
| `Tablet/Inspector/` | The inspector: the focused cell, the row, Referenced By, and column statistics |
| `Tablet/Query/` | The SQL editor, query results, and saved queries |
| `Tablet/Palette/` | Jump To (⌘K) |
| `Tablet/Compare/` | Comparing two databases |
| `Tablet/Intelligence/` | Apple Intelligence: writing, naming, and explaining queries, and filters from a description |
| `Tablet/Intents/` | Shortcuts, Siri, and Spotlight: actions, entities, and the library of opened databases |
| `Tablet/Platform/` | The differences between AppKit and UIKit that the rest of the app uses |
| `Tablet/MCP/` | The MCP server's settings and the windows it can see |
| `TabletQuickLook/` | The Quick Look preview extension |
| `SQLiteCore/` | The engine package (opening, schema, keyset paging, values, sidecars, and errors) and the `TabletMCP` server |
| `Config/` | `.xcconfig` build settings, Info.plists, and export options |
| `Scripts/` | Project-format check, formatter, and test-corpus generator; `release/` for signed releases |
| `Packaging/` | Homebrew cask template |
| `Perf/` | Performance fixtures, benchmark harness, and regression check |
| `Probes/` | Throwaway spike experiments kept as evidence; not built or linted |
| `docs/` | Spike results, CI and release notes, and decision records |

## Pull requests

- Keep each pull request focused, and describe how you tested it; the template has a checklist.
- Mechanical changes (formatting, renames) go in their own commits.
- CI must pass. If a check fails for reasons outside your change, say so in the pull request.

## Reporting bugs

Use the bug report form. Don't attach databases that contain personal data. The schema
(`sqlite3 your.db .schema`) and the journal mode are usually enough, and the smallest database
that reproduces the problem is ideal.
