# 0010: The diagram of tables and keys

**Status:** accepted (December 2026)

## Context

A diagram of tables and the foreign keys between them is the quickest way to learn an unfamiliar
schema. Schemas range from a handful of tables to hundreds (generated ORMs, Core Data stores with
many entities), so the diagram must lay itself out, stay readable, and not cost hundreds of
megabytes to draw.

## Decision

### One read, then a layered layout

`SQLiteDatabase.schemaGraph()` reads every ordinary table of the main schema, its columns, and
every foreign key in two statements (`pragma_table_list` joined with `pragma_table_info` and
`pragma_foreign_key_list`). Keys that name no columns resolve to the referred-to table's primary
key; keys to missing tables or columns are left out. Names match as SQLite matches them, folding
only ASCII letters (`isSameSQLName(as:)`), so `É` and `é` stay different tables.

`DiagramLayout` places tables without measuring views, so it can be tested and computed once:

1. Tables connected by keys either way form groups, largest first; tables with no keys go last,
   in rows.
2. In each group, keys that close a cycle (found by a depth-first walk in name order) are
   ignored for placement, and a table's column is one more than the furthest table it refers
   to. Referred-to tables are on the left, so every key points left.
3. A few sweeps of the barycenter heuristic order each column to shorten and uncross keys.

Keys that span several columns pass behind the boxes in between; routing them around would need
dummy nodes, which isn't worth it yet.

### Draw only what's on screen

A box is a SwiftUI view sized for the zoom, with its fonts scaled rather than the view, so text
stays sharp. Only the boxes within 300 points of the visible area exist. With all 400 tables of a
generated schema as views the window took 710 MB; with the visible ones, 171 MB. Keys are drawn
on a `Canvas` the size of the visible area, translated to the scroll position, for the same
reason. The cards and layout are worked out once per schema and Keys Only setting, not on every
scroll or hover.

Scrolling uses `ScrollPosition` points computed from the layout, since a box that isn't on screen
has no view for `ScrollViewReader` to find. The area under the toolbar and sidebar doesn't count
as visible when deciding whether to scroll to a table chosen in the sidebar. A table chosen by
clicking its box is never scrolled, so a double-click lands on it twice.

## Consequences

- A table's box shows its key columns first, then others, up to 14 rows, then "N more columns".
- VoiceOver reaches only the boxes near the visible area; the sidebar lists every table.
- Views, virtual tables and attached schemas aren't drawn.

## Revisit when

- Core Data stores are supported: their relationships should appear as synthesized keys.
- People ask to arrange boxes themselves: positions would then need saving per database.
