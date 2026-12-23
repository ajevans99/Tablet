# 0012: Core Data and SwiftData stores

**Status:** accepted (December 2026)

## Context

Apple developers open Core Data and SwiftData stores more than almost any other SQLite file, and
those stores are hard to read raw: tables are `ZLIBRARYITEM` and `Z_2TAGS`, columns are
`ZFIRSTNAME`, dates are seconds since 2001, `Z_ENT` is a number, and relationships are plain
integer columns that SQLite knows nothing about, so foreign-key navigation, Referenced By and the
diagram did nothing. Everything needed to do better is in the file. The findings below were
checked against stores that Core Data and SwiftData on macOS 27 wrote.

## Decision

### Recognizing a store and reading its model

A database with both `Z_PRIMARYKEY` and `Z_METADATA` tables is treated as a store.
`Z_PRIMARYKEY` lists every entity: its number (`Z_ENT`), name and superentity. Rows whose values
Core Data wouldn't write (a text `Z_ENT`, say) are skipped.

`Z_MODELCACHE.Z_CONTENT` holds the model Core Data saved: a keyed archive of
`NSManagedObjectModel`, compressed with raw DEFLATE (`NSData`'s `.zlib`). SQLiteCore inflates it
with the Compression framework, refusing anything over 64 MB, and decodes it with
`NSKeyedUnarchiver`'s secure coding, which is what Core Data itself does when it opens the store.
With the model, columns get their attribute and relationship names and types. Without it, because
the table was dropped or the archive won't decode, names come from the tables alone (`ZAUTHOR` is
`Author`, dates are `TIMESTAMP` columns), and relationships can't be told apart from integers.

`SQLiteDatabase.coreDataStore()` returns a `CoreDataStore`, or `nil` for any other database. It's
read once per `PRAGMA schema_version` and shared by every connection to the file, so reading
pages and refreshing after another app's write cost nothing extra.

### How tables and columns map

- Each root entity has a table named `Z` and its name in capitals; its subentities share it and
  are told apart by `Z_ENT`. Core Data's own entities (numbered 16000 and up: persistent history
  and CloudKit) use `A` instead of `Z`.
- Attributes are `Z` and the name in capitals. When entities sharing a table declare the same
  name, Core Data adds a number, in entity order: `ZEDITION`, `ZEDITION1`. Tablet matches the
  same way, and titles those columns by entity (`Alpha.edition`, `Beta.edition`) so they stay
  distinct.
- A to-one relationship is a column holding the `Z_PK` of the destination row, with a `Z<n>_NAME`
  column for the destination's entity when it has subentities. `Z_FOK_NAME` is a row's position in
  an ordered relationship.
- A many-to-many relationship has a join table `Z_<n>NAME`, numbered for the entity that owns it,
  with a `Z_<entity>NAME` column for each side, or `REFLEXIVE` when an entity relates to itself.
- Dates are seconds since 1 January 2001, shown in the user's time zone; booleans are integers;
  UUIDs are 16-byte BLOBs.

### Relationships as foreign keys

To-one relationships, join-table columns and the persistent-history links (a change to its
transaction, a transaction to its author and bundle strings) become `ForeignKeyInfo` values with
`isFromCoreDataModel` set. They're added wherever SQLite's own keys are read: `describe`,
`structure`, query result columns, `incomingForeignKeys` and the schema graph. So following a
relationship, Referenced By, previews in the inspector and the diagram all work unchanged, and
the Structure view says "Core Data model" where SQLite keys show their actions. A key is only
made when both tables exist.

### What the app shows

The sidebar groups Entities, Join Tables and System. Tables, columns, the filter bar, Jump To,
the inspector and the diagram use model names, with SQL names in help tags and still accepted
when typed. A title is accepted in a filter only when no other column has it as its title or
name. `Z_ENT` shows entity names and dates show as dates; the inspector offers both readings.
Queries are untouched: they use SQL names, and results show values as stored.

The MCP server adds `core_data` to `list_tables` and `describe_table`, with each column's model
name and role, and marks synthesized keys `from_core_data_model`, so an assistant can write
correct SQL (`datetime(col + 978307200, 'unixepoch')` for a date).

SwiftData's `default.store` is the same format. Its `-wal`, `-shm` and `-journal` files are
declared as related items so the sandbox lets SQLite read them.

## Consequences

- A store written by a much newer Core Data whose archive doesn't decode falls back to names from
  the tables, not an error.
- Decoding the model runs Foundation's unarchiver on data from the file. Secure coding limits it
  to the model's classes, but a malformed archive could still raise an Objective-C exception.
  That risk is the same as Core Data opening the file.
- Transformable and composite attributes show as their stored BLOBs or columns.
- Revisit if Core Data changes its naming (the scheme has been stable since macOS 10.4), or to
  read `Z_METADATA`'s property list for model version hashes.
