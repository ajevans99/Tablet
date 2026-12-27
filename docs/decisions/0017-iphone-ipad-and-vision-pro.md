# 0017: iPhone, iPad and Apple Vision Pro

**Status:** accepted (December 2026)

## Context

Tablet was a Mac app: a SwiftUI document app with an `NSTableView` grid. The engine,
`SQLiteCore`, uses no AppKit, and SwiftUI's `DocumentGroup` runs on iOS, iPadOS and visionOS.
On iPhone and iPad, databases arrive through Files, iCloud Drive and other apps, and developers
want to read an app's database on the device that runs it.

## Decision

### One target per product

`Tablet` and `TabletQuickLook` each build for macOS, iOS and visionOS from a single target, with
`SDKROOT = auto` and `SUPPORTED_PLATFORMS` in `Config/Project.xcconfig`. `TARGETED_DEVICE_FAMILY`
is `1,2,7`, and there's no Mac Catalyst or "Designed for iPad" build. Settings that only apply to
the Mac use `[sdk=macosx*]` conditions: the App Sandbox, hardened runtime, user-selected files,
incoming connections, entitlements and run paths. Code that differs uses `#if os(macOS)`, and
files named `…+UIKit.swift` hold the UIKit counterparts of Mac views. SQLiteCore declares iOS and
visionOS 27, and the app links `TabletMCP` only on macOS (`"platforms": [ "macos" ]` in the
project file).

### The grid

The Mac keeps its `NSTableView`. On the other platforms, the grid is a `UICollectionView` with
`GridLayout`, which computes every frame from the row height and the column widths and keeps no
attributes for cells off screen. Both grids page through the same `GridModel`, so sorting,
filters, live changes and foreign keys work the same way. Cells draw text typeset off the main
thread, with no subviews, and headers and row numbers are pinned supplementary views. With a
hardware keyboard (`GCKeyboard.coalesced`), the grid becomes first responder, and the arrow keys,
Return and type-select work as they do on the Mac. Without one, the grid doesn't take focus,
because UIKit would otherwise show the onscreen keyboard when a menu opens.

### Opening files

`DocumentGroup` shows the system document browser, and `LSSupportsOpeningDocumentsInPlace` lets
Tablet read the file itself rather than a copy. Opening a file grants only that file, not the
`-wal` and `-shm` files beside it, so a WAL database opens `immutable` and Tablet says recent
changes may be missing, as Quick Look does ([0014](0014-quick-look.md)). Under Folder Access in
Settings, you can grant a folder. `FolderAccess` keeps it as a bookmark, and databases in it open
with their log and show live changes. The Simulator grants the log files anyway, so test there
with `-TabletDenySidecars YES`, which blocks them outside a granted folder.

An app can't create or open a document in a `DocumentGroup` from code on iOS. Open Sample Database
on the launch screen copies a small bookshop database into Tablet's folder in Files, then shows it
in a full-screen cover: the document window's `SessionView`, with its own title and Close button.
UIKit presents the cover, because SwiftUI drops one attached to the launch screen.
This also works where the document browser doesn't. In the iOS 27.3 beta (24C5049d) simulator, the
browser inside any document app shows the app's own folder as empty.

Files that other apps share open the same way when Tablet is running. SwiftUI opens a file when it
makes a window for it, as at launch or beside an open database on iPad. It drops one sent to a
window that exists (iOS 27.0 and 27.3 beta), which on iPhone is every file sent while Tablet runs.
A scene delegate, `SharedFileOpener`, gets those files, and `DatabaseCover` shows each one over
the window. Closing it returns to what was there.

On the Mac, Tablet declares that it can open any file, because a SQLite file can have any
extension. On iPhone, iPad and Apple Vision Pro that would put it in the share sheet of every photo
and PDF, so there it declares only database types (`TABLET_FALLBACK_TYPE`). A database with an
unusual extension opens from Tablet's own file browser, which still offers every file.

iOS never finishes opening a document from iCloud Drive when it finds an unresolved conflict first:
the launch screen stays over the window. `ConflictedDocuments` asks such a document to open, which
shows the current version.

### What each platform has

| | Mac | iPhone, iPad, Apple Vision Pro |
|---|---|---|
| Browsing, structure, inspector, statistics, diagram, queries, export, Compare | Yes | Yes |
| Commands | Menu bar | More menu, plus the menu bar on iPad |
| Settings | Settings window | A sheet that also has About and Help |
| Compare | A window | A sheet |
| Export | Asks where to save; progress and Show in Finder are in the status bar | Writes a temporary file; progress and Share are in a card over the rows (`ExportCard`) |
| Inspector | A column | A column on iPad, a panel on Apple Vision Pro, and a sheet with its own bar on iPhone, which has buttons for the previous and next row |
| Query editor | A split view, with a completion menu | A split view on iPad and Apple Vision Pro. On iPhone, results in a sheet over the SQL, or beside it in landscape. Run and History are in the toolbar, and completions in a bar of glass over the SQL's bottom edge |
| Quick Look extension | Finder | Files, except on Apple Vision Pro, where the App Store doesn't accept one |
| iOS Simulator databases, MCP server | Yes | No |

### Query results on iPhone

The results are a system sheet, so its glass, corners and gestures are iOS's own. It appears once a
query runs and can't be dismissed, only lowered. It rests at three heights: a bar with the row count
and timing, just below the last line of SQL, or just below the toolbar, which keeps Run in reach.
Editing the SQL lowers it, and running raises it. Exporting raises it too, to show the file.
An error with no earlier rows gets a short sheet.

A view can't present a sheet while it's presenting another, so while the results are up, the results
sheet presents the inspector, Settings, comparisons and alerts (`SessionModals`). The filter field
moves into it as well. In landscape, where iOS makes every sheet cover the screen, the SQL and the
rows are side by side instead.

### On Apple Vision Pro

visionOS shows the document browser without `DocumentGroupLaunchScene`, so there's no button for the
sample. Tablet adds it to its folder in Files the first time it launches instead. Windows are glass,
where the accent color, the system's red and pink, and a faint selection tint are hard to see, so
visionOS has its own accent color, SQL colors and selection. It also doesn't take Icon Composer
files: its icon is `AppIconVision` in the asset catalog, drawn from the same artwork.

## Consequences

- The Mac app keeps its bundle, sandbox, signing and release process. `archive.sh` builds
  `generic/platform=macOS`, and `xcodebuild` without a destination still picks macOS.
- CI builds Release for generic iOS and visionOS devices without signing
  ([docs/ci.md](../ci.md)). `mac.sh` makes the Mac download ([docs/release.md](../release.md)). The
  App Store builds of all three are made separately ([docs/app-store.md](../app-store.md)).
- `.swift-format` sets `indentConditionalCompilationBlocks` to `false`, so an `#if` inside a
  modifier chain doesn't reindent the whole view.
- iPhone and iPad were checked in the iOS 27.3 simulator. The visionOS app was checked in the
  visionOS 27.3 simulator by launching it into each view, not by hand: gestures there are untested.
