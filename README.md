# Tablet

A native macOS SQLite browser. Open source under the [MIT License](LICENSE).

Tablet opens databases of any size read-only, browses tables in a virtualized AppKit grid
that keeps each value's SQLite storage class visible (numbers, text, NULL, BLOBs), and runs
in the App Sandbox. It's built with SwiftUI's 2027 document API, `NSTableView`, and
[GRDB](https://github.com/groue/GRDB.swift).

> **Status:** week-one spike. Browsing only: no SQL editor and no editing yet. Measurements
> and findings are in [docs/spike-results.md](docs/spike-results.md).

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
```

Or open `Tablet.xcodeproj` in Xcode and run the **Tablet** scheme.

## Layout

| Path | What's there |
|---|---|
| `Tablet/` | The app: `App/`, `Document/` (document API adoption), `Model/`, `Grid/` (the `NSTableView` grid), `Views/` (SwiftUI). This is a synchronized folder, so new files don't touch the project file. |
| `SQLiteCore/` | Swift package with the database engine: read-only opening, schema introspection, keyset paging, cancellation. Depends only on GRDB, so App Intents and extensions can reuse it. |
| `Config/` | Build settings as `.xcconfig` files, the Info.plist (document types) and export options. |
| `Perf/` | Fixture generator and benchmark harness. |
| `Probes/` | Throwaway experiments kept as evidence for the spike report. |

Build settings live in `Config/*.xcconfig` rather than in the project file, so changes are
reviewable as plain text.

## Signing for distribution

The same sandboxed target produces both the Mac App Store and the Developer ID build. To sign
with your team, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` (gitignored)
and set `DEVELOPMENT_TEAM`, then archive and export with
`Config/ExportOptions-AppStore.plist` or `Config/ExportOptions-DeveloperID.plist`.

## Performance harness

The budgets: open a 10 GB database in under a second, and no scroll hitches on a
million-row table.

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

Launch arguments for experiments: `-TabletSelectTable <name>`, `-TabletScrollBenchmark <seconds>`,
`-TabletScrollSpeed <points/s>`, `-TabletScrollJumpInterval <seconds>`,
`-TabletScrollBenchmarkDelay <seconds>`, `-TabletOpenMode readOnly|immutable`,
`-TabletSidecarAccess NO`, `-TabletFallbackToImmutable NO` and `-TabletQuitWhenDone YES`.
