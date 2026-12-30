# App Store copy: first localization pass

These are draft translations of [the canonical English listing](../listing.md),
not changes to the live App Store Connect record. Use the localized name,
subtitle, promotional text, keywords, and description for the corresponding
store locale. Append the Mac-only section on the Mac only, as in the English
listing. Bundle ID, URLs, privacy answers, price, license, and other shared
metadata remain unchanged.

| App language | Storefront locale | Copy |
|---|---|---|
| Spanish | es-ES | [Spanish](es-ES.md) |
| German | de-DE | [German](de-DE.md) |
| French | fr-FR | [French](fr-FR.md) |
| Japanese | ja | [Japanese](ja.md) |
| Simplified Chinese | zh-Hans | [Simplified Chinese](zh-Hans.md) |

The app's native string catalog is a first pass covering the main common
navigation, database browser, inspector, query UI, filtering, simulator browser,
diagram, comparison, settings and several UIKit/AppKit and accessibility labels.
Database contents, identifiers, SQL syntax, format names, and technical
diagnostics are intentionally not translated. Quick Look supplies its own localized
presentation phrases to SQLiteCore's HTML renderer; database content is
still escaped and is not translated. Remaining product work includes the
App Intents titles, descriptions, ordinary parameter labels, several dialogs
and errors, and the most common SQL error wrappers are translated as well.
Apple's generated parameter summaries, suggested invocation phrases and entity
numeric formats need native metadata extraction and testing. Remaining work
includes less common dynamic messages and localized screenshots. Native testing against real database
identifiers and long translations (especially German and French) is still
needed on iPhone, iPad, Mac and Vision Pro.

Run `python3 Scripts/check-localizations.py` to verify catalog completeness
for its listed keys, placeholder signatures and storefront field limits.
This check does not prove every displayed string has a catalog entry, nor
replace native-language review or an on-device locale smoke test.
