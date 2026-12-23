# 0019: Usage data

**Status:** accepted (December 2026)

## Context

To decide what to improve, we need to know which features people use and on which systems. Tablet
opens private databases, so nothing in or about a database may be sent. Contributors build the app
from source, and CI and the performance harness launch it often; none of them should send anything.

## Decision

Tablet uses the [TelemetryDeck Swift SDK](https://github.com/TelemetryDeck/SwiftSDK) (3.x). It's on
by default, and people can turn it off with **Share usage data** in Settings. While it's off, Tablet
sends nothing, and turning it off discards anything still queued. If it's off at launch, the SDK
doesn't start.

### What's sent

| Event | Sent when | Parameters |
|---|---|---|
| `Database.opened` | A window opens a database | `isCoreData`, `isSnapshot`, `isSample` |
| `Database.openFailed` | A database doesn't open | `reason`: one of six kinds |
| `View.shown` | Structure or Diagram appears | `view` |
| `Query.run` | Someone runs a query | |
| `Relationship.followed` | Someone follows a foreign key, or opens the rows that refer to one | |
| `Rows.exported` | An export finishes | `format` |
| `Databases.compared` | A comparison's schemas are ready | |
| `MCPServer.started` | The MCP server starts | |

The SDK adds an event for each session and for a new installation. Every event carries the app, SDK
and system versions, device model, language, region, time zone, how many sessions and days Tablet has
been used and for how long, and `channel` (`app-store` or `direct`). It also carries an identifier,
hashed on the device: the vendor identifier, or on the Mac a random one. TelemetryDeck hashes it again
with its own salt, keeps data in the EU, and says it never stores IP addresses.

`Analytics.Event` is an enum whose cases hold only flags and other enums, so there's no way to pass a
name, a path, SQL or an error's text. Keep it that way.

Tablet leaves out three of the SDK's default processors. Accessibility settings can say something
about a person's health, and Tablet has no use for display sizes or calendar fields.

### Who sends it

Only builds with a `TABLET_RELEASE_CHANNEL`. `Scripts/release/appstore.sh` and `archive.sh` set it;
it's empty otherwise, so builds from source, CI, screenshots and the performance harness send nothing
and don't show the setting. To try it, set the channel in `Config/Local.xcconfig`. Debug builds mark
their events as test data, which TelemetryDeck shows only in Test Mode.

The SDK starts when Tablet first comes to the front, so an action that Shortcuts runs in the
background doesn't count as a session. The Quick Look extension doesn't include the SDK.

## Consequences

- The Mac app needs `com.apple.security.network.client`. TelemetryDeck is the only thing it connects to.
- The App Store privacy label lists Device ID and Product Interaction, used for analytics, not linked
  to the user and not used for tracking. The privacy manifest says the same.
- A change to what's sent needs the same change here, in the privacy policy and, if it adds a kind of
  data, in the label and the manifest.
- The app ID and namespace are in the source, as they are in any copy of the app. TelemetryDeck's
  server accepts any namespace without an error, so check a new one in the dashboard.
- Verified in the iPhone simulator: the events and their contents, and turning the setting off and on
  while Tablet runs. Verified on the Mac: sending from inside the sandbox.
