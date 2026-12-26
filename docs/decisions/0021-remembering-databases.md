# 0021: Remembering databases, and files that go missing

**Status:** accepted (December 2026)

## Context

To the system a document is one file, but a database can be two: the file and its write-ahead log
(`-wal`). What Tablet keeps about a database was found by the file's path. That caused three problems:

- Renaming or moving a database lost its saved queries and history.
- What a window showed was in the scene's storage. On iPhone one scene shows many databases, and a
  database opened again, rather than restored by the system, started over.
- If a file was moved or deleted while it was open, or opened without its log, Tablet showed less and
  said little or nothing.

Bracket had the same problem with schemas and solved it first (its decision 0009). Its tests showed that
neither way of finding a file is enough by itself:

| What happened | Path | Bookmark |
|---|---|---|
| Renamed or moved | Lost | Found |
| Replaced by an app that saved it | Found | Found |
| Replaced, then renamed | Lost | Lost, unless it was renewed in between |

## Decision

- **Each database has one record** (`DatabaseRecords`, kept by `DatabaseMemory`): its path, a bookmark,
  and what its window showed. Its queries are in a file named by the record's identifier. A database is
  found by path first. If no record has that path, Tablet looks for a record whose own file is gone and
  whose bookmark leads there. Bookmarks are renewed each time the file is read.
- **Opening a database shows what its window showed**, however it's opened. The inspector comes back only
  where it fits beside the rows.
- **Earlier queries are taken over** when their database opens. The library that Shortcuts uses already had
  bookmarks, so they're found even if the file was renamed before the update.
- **A database that moves while it's open is followed.** Apple's SQLite notices the move and fails every
  read from then on with a disk I/O error, including from new connections at the new place, until all
  the earlier ones are closed. SwiftUI keeps the document's first connection, so `closeAll()` closes them
  explicitly. Once a second, Tablet checks that the file is there, which also notices `rm`.
- **A banner says what's missing** (`FileBanner`), over tables and queries, and on iPhone over the table
  list as well, which is the first screen there. It covers a file that's gone or in the Trash, a log that
  can't be read, and on a Mac, a log that isn't there.

## Consequences

- Tablet keeps the last 300 databases' records. Those with saved queries are kept however old they are.
- A copy of a database is a new database, without the original's queries.
- Tablet can't tell whether a database without a `-wal` file was closed properly or separated from it,
  so on a Mac the banner says what would be missing if it was. On iPhone and iPad it can't see whether
  there's one at all until someone allows the folder.
- A window killed within a second of a change loses that change.
