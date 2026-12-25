# 0014: Quick Look previews

**Status:** accepted (December 2026)

## Context

Pressing Space on a database in Finder shows a generic icon, so you have to open a file to learn
what's in it. macOS has no previewer for SQLite. Tablet already knows how to read any database
cheaply: the header, the schema, row counts without a scan, and one page of rows.

## Decision

### A data-based preview extension

`TabletQuickLook.appex` is embedded in `Tablet.app/Contents/PlugIns`. Its `PreviewProvider`
(`TabletQuickLook/PreviewProvider.swift`) is a `QLPreviewProvider`, set up with
`QLIsDataBasedPreview` in `Config/TabletQuickLook-Info.plist`. It returns an HTML page instead of
a view, and Quick Look shows the page in its own web view. That keeps the extension small, with
nothing to lay out or keep alive. It handles `org.sqlite.sqlite3`, which Tablet declares for
`.sqlite`, `.sqlite3`, `.db`, `.db3`, `.s3db`, `.sl3` and SwiftData's `.store`. A file with one of those extensions that
isn't SQLite throws, and Quick Look falls back to its generic preview. Files
with other extensions get a dynamic type, which an extension can't name, so they aren't previewed.
Tablet doesn't claim `public.database`, which would take over other apps' files.

### What it shows

`DatabasePreview` in SQLiteCore builds the page, so it's unit-tested with the rest of the engine:

- A summary: Core Data store or SQLite database, the file's size, how many tables and views,
  and WAL mode, a UTF-16 encoding or a user version when they apply.
- Every table and view, up to 200, with its column count and row count. The row count comes from
  `sqlite_stat1` or the rowid range (`≈`), or is exact when the sample read every row. Views
  aren't counted.
- The first 20 rows of the first 5 tables that have any, 24 columns at most. TEXT is cut to 120
  characters, and BLOBs show only their size. Nothing scans a table, so a million-row file
  previews in about 200 ms, most of it launching the extension.
- Core Data and SwiftData stores show their model as the app does: entity and property names,
  `Z_ENT` numbers as entity names and dates counted from 2001. Core Data's own tables come last
  and aren't sampled. Join tables are listed but not sampled.

The page has no scripts or external resources, and it follows the light or dark appearance.
Everything from the database is HTML-escaped by Unicode scalar rather than by `Character`. A
prepended mark such as U+0600 joins the `<` after it into one grapheme cluster, which a
per-`Character` escaper would let through as markup.

### Read-only, and the sandbox's limits

The extension is sandboxed with read-only access to the file Quick Look hands it, and nothing
else. A WAL database's `-wal` and `-shm` files aren't granted, and Tablet's related-item types
don't help, because an extension has no document types. So when opening read-only fails for a
WAL database, the preview opens it `immutable`. The page then says recent changes may be missing:
content still only in the log isn't shown.

### One version, one bundle ID

An extension must have its app's version and an ID that starts with the app's.
`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` moved from `Config/Tablet.xcconfig` to
`Config/Project.xcconfig`, where both targets get them. `TABLET_BUNDLE_IDENTIFIER` there is the
app's ID, and the extension's is that plus `.QuickLook`. `Config/Local.xcconfig` overrides
`TABLET_BUNDLE_IDENTIFIER` rather than `PRODUCT_BUNDLE_IDENTIFIER`. The extension sets its ID
after including `Local.xcconfig`, so an old-style override can't give both bundles one ID, and
`archive.sh` refuses a `Local.xcconfig` that sets `PRODUCT_BUNDLE_IDENTIFIER`. The extension sets
`SKIP_INSTALL`, so an archive contains only `Tablet.app`.

### The project file

`Tablet.xcodeproj/project.xcproj` is Xcode's JSON format, and the target was added by hand. The
extension's product is a member of the app's copy phase through
`"target-membership": [ { "build-phase": "Tablet/copy/Embed Foundation Extensions",
"code-sign-on-copy": true } ]`. The phase itself is `{ "kind": "copy", "name": …,
"bundle-base-path": "plugins-directory" }`, and the app lists the extension under `dependencies`.
`xcprojformatter` drops keys it doesn't understand instead of failing, which made it a usable
check for this syntax.

## Consequences

- `Scripts/release/verify-signature.sh` and CI check every extension in the app: its signature,
  hardened runtime, sandbox and lack of `get-task-allow`. The release script also checks that
  its version matches the app's. Both fail if `TabletQuickLook.appex` is missing.
- `qlmanage -p` crashes before reaching any extension on macOS 27.3. That includes Apple's own
  extensions, so it can't test the preview. A small app hosting a `QLPreviewView` can.
  Previewing in Finder needs Tablet to have been opened once, or to be in `/Applications`, so
  that Launch Services has registered the extension.
- The Homebrew cask's `zap` removes the extension's container too.
- No thumbnails: Finder's icons stay the document icon. A thumbnail extension could reuse
  `DatabasePreview` if one turns out to be wanted.
