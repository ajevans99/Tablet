# 0013: Databases in the iOS Simulator

**Status:** accepted (December 2026)

## Context

The databases Apple developers most often want to look at belong to the app they're building,
running in the iOS Simulator. Finding one means digging through
`~/Library/Developer/CoreSimulator/Devices/<UDID>/data/Containers/Data/Application/<UUID>/`,
where both folder names are UUIDs that change when a simulator is created or an app is
reinstalled. Tablet is sandboxed, so it can't read that folder until the user picks it.

## Decision

### One grant, kept as a bookmark

The Simulators tab of the welcome window (also File > Open from Simulator…) asks once for the
Devices folder, opening the panel there. Picking `CoreSimulator` or `Developer` works too: Tablet
looks for the Devices folder inside. The grant is kept as a read-only security-scoped bookmark in
user defaults, using the `com.apple.security.files.bookmarks.app-scope` entitlement in
`Config/Tablet.entitlements`. Xcode merges the sandbox build settings into that file. The bookmark is
resolved in `applicationWillFinishLaunching`, before windows are restored, and accessed until
Tablet quits. That way a simulator database in Open Recent or a restored window opens just as
one picked from the list does. The tab's menu can pick another folder or stop reading it.

### What's listed

`SimulatorDatabases.scan` in SQLiteCore reads each device's `device.plist` (name, runtime, whether
it's booted, when it was last used, whether it was deleted). Booted devices come first, then the
most recently used, and devices with nothing to show are left out. On each device:

- **Apps the user installed**: those under `Containers/Bundle/Application`, named from their
  `Info.plist`. Their data containers are matched by the identifier in each container's
  `.com.apple.mobile_container_manager.metadata.plist`. Apple's own apps have data containers but
  no installed bundle, so they're skipped without being searched.
- **App groups** that aren't Apple's (`group.com.apple.…`), named after the installed app whose
  identifier they extend: `group.com.example.notes` belongs to `com.example.notes`, or to
  `com.example.notes.dev` if that's what's installed.
- **Databases**: files whose first 16 bytes are SQLite's header, whatever they're named, so
  SwiftData's `default.store` and GRDB's `db.sqlite` are found alike. Foundation's and WebKit's
  own databases (`Library/HTTPStorages`, `Library/WebKit`, `SystemData` and URLCache's
  `Library/Caches/…/Cache.db`) are left out. Each container is searched 12 folders deep and up to
  20,000 files.

Each database shows its folder in the container, its size and when it last changed. That's why the
privacy manifest declares the file timestamp API (reasons DDA9.1 and 3B52.1). Apps with more
than four databases start collapsed. The list is read again each time the tab appears. On this
Mac's 38 simulators that takes 0.8 s, off the main thread.

## Consequences

- Granting access can't be checked by an automated test: the open panel is what extends the
  sandbox. Tests cover the scanning against a folder laid out like CoreSimulator's.
- An app reinstalled in the simulator gets a new container, so its databases in Open Recent stop
  opening. The Simulators tab always lists the current ones.
- Databases in app extensions' containers (`Data/PluginKitPlugin`) aren't listed; revisit if
  widgets' stores turn out to be wanted.
