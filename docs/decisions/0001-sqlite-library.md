# 0001: Use the SQLite library that ships with macOS

**Status:** accepted, Phase 1 (December 2026)

## Decision

`SQLiteCore` links the system `libsqlite3` through GRDB's default `GRDBSQLite` target. Tablet
doesn't bundle its own SQLite build and doesn't load SQLite extensions.

## What the system library provides

Measured on macOS 27.3 (26C5047e) with `PRAGMA compile_options` and the 27.3 SDK:

- **SQLite 3.54.0** (`2026-04-09 … aapl`). The Xcode 27.0, 27.1 and 27.3 SDK headers all declare
  3.54.0.
- **FTS3, FTS4 and FTS5**, **R\*Tree** (no Geopoly), `dbstat`, `bytecode`/`tables_used`,
  `carray`, math and percentile functions, the session and pre-update-hook APIs, WAL snapshots,
  column metadata and `USE_URI` (needed for `immutable=1`).
- **JSON** is part of the core since 3.38: `json_extract`, `->>` and `jsonb()` all work, so
  generated columns and views that use JSON can be browsed.
- **No loadable extensions:** the library is built with `SQLITE_OMIT_LOAD_EXTENSION`, and
  `sqlite3_enable_load_extension` isn't even available to Swift from the macOS SDK.
- Limits worth knowing: `MAX_COLUMN=2000`, `MAX_ATTACHED=10`. `ENABLE_UNKNOWN_SQL_FUNCTION`
  lets a view that calls an app-defined function be prepared; it fails only when run.

## Options considered

GRDB 7.12.1 (the latest release, November 30, 2026) offers three SQLite configurations:

| Option | How | Verdict |
|---|---|---|
| System SQLite | The default SPM product | **Chosen.** Newest SQLite of the three on macOS 27, security fixes arrive with OS updates, nothing to build or ship. |
| Custom SQLite build | `GRDBCustom.xcodeproj` with SQLiteLib and custom compile flags | GRDB documents it as incompatible with SwiftPM, so it would replace our local package with an Xcode subproject in the JSON project. It pins SQLite **3.47.2**, which is *older* than the OS's 3.54.0. |
| SQLCipher | Edit GRDB's `Package.swift` (a fork) and depend on SQLCipher.swift | Only needed to open encrypted databases. Adds a fork to maintain and a crypto library with export-compliance paperwork. |

GRDB has no package traits or other SwiftPM-native way to swap the SQLite library.

## Extensions, the sandbox and the App Store

Loadable extensions aren't an option worth pursuing even with a custom build:

- The App Store build can't download and run code (App Review Guideline 2.5.2), so it could only
  load extensions Tablet itself ships.
- Both builds use the hardened runtime. Its library validation rejects dylibs not signed by Apple
  or our team unless we add `com.apple.security.cs.disable-library-validation`, which weakens
  both builds because they share entitlements.
- Extensions Tablet shipped itself would be statically linked anyway, with no loader involved.

## Consequences

- Tables that need a module macOS doesn't have (sqlite-vec's `vec0`, SpatiaLite, Geopoly, custom
  FTS tokenizers) still appear in the schema, but describing or reading them throws
  `SQLiteCoreError.sqlite(code: 1, message: "no such module: vec0")`. The failure is confined
  to that table (`virtualTablesHideHiddenColumnsAndMissingModulesStayIsolated`). The UI should
  say which module is missing rather than treat the database as broken.
- SQLCipher and other encrypted databases fail the header check and report
  `SQLiteCoreError.notADatabase`.
- The SQLite version follows the user's macOS. Query plans can change between OS releases; the
  tests that assert plans run in CI on the hosted image's macOS.

## Revisit when

- Users ask to open SQLCipher databases often enough to justify maintaining a GRDB fork.
- Tables backed by extensions (for example vector search) become a common request; the likely
  answer is statically linking specific extensions in a custom build, not loading them.
- GRDB adds a SwiftPM-compatible way to use a custom SQLite, or Tablet needs a SQLite feature
  newer than the one macOS ships.
