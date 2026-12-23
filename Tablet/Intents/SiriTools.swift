#if SIRI_AI_PREVIEW
import AppIntents

// Custom actions for Siri AI, a developer preview in the 27.3 SDKs. Only development-signed and
// internal TestFlight builds get them, and while an app has any tool intent, Siri stops offering
// its App Shortcuts. Build with `TABLET_SWIFT_CONDITIONS=SIRI_AI_PREVIEW` to try them. See
// docs/decisions/0018-app-intents.md.
//
// Siri reads each action's title, description and parameters to decide when to call it: it
// can get a schema, write SQL for Run SQL, and show a table.

@available(macOS 27.3, iOS 27.3, visionOS 27.3, *)
extension GetSchemaIntent: ToolIntent {}

@available(macOS 27.3, iOS 27.3, visionOS 27.3, *)
extension RunSQLIntent: ToolIntent {}

@available(macOS 27.3, iOS 27.3, visionOS 27.3, *)
extension CountRowsIntent: ToolIntent {}

@available(macOS 27.3, iOS 27.3, visionOS 27.3, *)
extension RunSavedQueryIntent: ToolIntent {}

@available(macOS 27.3, iOS 27.3, visionOS 27.3, *)
extension OpenTableIntent: ToolIntent {}
#endif
