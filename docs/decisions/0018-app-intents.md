# 0018: Shortcuts, Siri and Spotlight

**Status:** accepted (December 2026)

## Context

Shortcuts, Siri and Spotlight work with apps through App Intents. A database browser has actions
that are useful without a window, such as counting a table's rows, exporting a table or running
a saved query. Siri AI, in beta since the 27.0 releases, can call an app's own actions only in a
developer preview in the 27.3 SDKs. The preview reaches development-signed and internal
TestFlight builds only, and an app with any such tool action loses its App Shortcuts in Siri
([Apple](https://developer.apple.com/documentation/appintents/bringing-custom-actions-and-content-to-siri)).
No App Intents schema domain describes databases. Files, Reader and Spreadsheet come closest, but
they're Shortcuts-only domains, and a database isn't a document, a book or a spreadsheet.

## Decision

### A library of opened databases

Actions run without a window, so they need files Tablet can still reach. When a window opens a
database, `DatabaseLibrary` records its name, a bookmark (security-scoped on the Mac), and its
tables and views, with Core Data entity names. It keeps the 50 most recent in `Library.json` in
Application Support. A file opened again keeps its identifier, so shortcuts that name it keep
working. On iPhone, iPad and Apple Vision Pro, an update can move the app's container, so paths
inside it are stored relative to it (`URL.stableFilePath`), and saved queries are found the same
way. Tablet records a file when a window opens it, not each time a live database reloads, so the
table list can be out of date. Actions look tables up when they run.

### Entities and actions

`DatabaseEntity`, `TableEntity` (`<database ID>:<table>`) and `SavedQueryEntity`
(`<database ID>:<query ID>`) come from the library and each database's saved queries.

| Action | Runs | Does |
|---|---|---|
| Open Database, Show Table | In the foreground | Shows the database, or a table in it, in Tablet |
| Count Rows | In the background | Counts a table's rows |
| Export Table | In the background | Writes a table to CSV, TSV or JSON |
| Run SQL, Run Saved Query | In the background | Runs a read-only statement and returns its rows as a file |
| Get Database Schema | In the background | Returns the `CREATE` statements, for other actions and models |
| Ask About Database | In the background | Answers a question with SQL written on the device |

Background actions open the file read-only with the same reader as a window, including sidecar
access and the `immutable` fallback. They stop after 20 seconds and return a file, with a snippet
of the first 8 rows. Like the SQL editor ([0006](0006-sql-queries.md)), Run SQL refuses any
statement that writes. Exported files go in `tmp/Intents/<UUID>/`, and Tablet removes folders
more than a day old.

### Showing a database

On the Mac, Open Database and Show Table open the file from its bookmark if no window shows it,
then select the table when the window appears. On iPhone, iPad and Vision Pro, an app can't open
a document in a `DocumentGroup` from code, and opening a file URL hands it to another app. So
these actions only bring forward a window that already shows the database. They start in the
background and check first, so "isn't open" appears in Shortcuts or Siri rather than behind
Tablet. Choosing a Spotlight result runs its entity's open action, so Tablet adds databases and
tables to Spotlight only on the Mac.

Each window sets `.appEntityIdentifier` to the table on screen, so Siri and Shortcuts know what
you're looking at.

### App Shortcuts

Six App Shortcuts need no setup: Ask About Database, Count Rows, Run Saved Query, Show Table, Open
Database and Export Table. Shortcuts shows a tile for each value of a parameter in a phrase. So
only Ask About Database, Count Rows and Run Saved Query name a database, table or query in their
phrases, and the others ask which one to use. Tablet updates these values when the library
changes, and at launch, because Shortcuts forgets them when Tablet updates.

### Ask About Database

`AskDatabaseIntent` asks the on-device `SystemLanguageModel` for one SQL statement that answers
a question, runs it read-only and shows the SQL with the rows. The prompt includes the schema,
trimmed to fit the model's context. Core Data tables are described by entity and attribute, with
the date format. If SQLite rejects the statement, the model gets its error and one more try.
Nothing leaves the device. When Apple Intelligence isn't available, the action says why.
Because the statement can only read, Tablet shows it instead of asking for confirmation first.

The model handles single tables and aggregates well. It can fail on joins through Core Data
relationships, and then the action says so.

### Siri AI, behind a flag

`Tablet/Intents/SiriTools.swift` makes Get Database Schema, Run SQL, Count Rows, Run Saved Query
and Show Table tool actions. It compiles only with `TABLET_SWIFT_CONDITIONS=SIRI_AI_PREVIEW`.
Release builds leave it out: the preview doesn't reach App Store or external TestFlight builds,
and including it would take Tablet's App Shortcuts out of Siri. CI builds with the flag so the
file keeps compiling. Revisit when Apple makes custom actions available to customers, which it
has announced for spring 2027.

## Consequences

- Verified on the Mac: Count Rows, Export Table, Run SQL, Get Database Schema and Ask About
  Database ran in process. Show Table opened a closed Core Data store and selected the table.
- Verified in the iPhone simulator: the App Shortcut tiles, Count Rows, Export Table, Run Saved
  Query after the container moved, and Show Table with the database open and closed.
- Not yet verified: Siri phrases, Spotlight results on the Mac, the actions on iPad and Vision
  Pro, and the Siri AI preview at run time; the flag build has only been compiled.
- The library has no Settings control yet. Removing `Library.json` clears it.
