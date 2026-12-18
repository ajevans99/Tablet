#!/bin/sh
# Generates the test corpus: small, deterministic SQLite databases covering the odd cases a
# browser has to handle. SQLiteCore's tests run this into a temporary directory; generate it
# yourself to open the files in Tablet by hand.
#
#   Scripts/generate-corpus.sh          # writes Corpus/ (ignored by git)
#   Scripts/generate-corpus.sh <dir>    # writes <dir>, replacing the corpus files in it
#
# Uses only the sqlite3 command-line tool (set SQLITE3 to use another one) and takes well under
# a second. Nothing is random: for a given sqlite3 build every database file is byte-identical
# from run to run. The only exception is the -wal and -shm files of wal.sqlite, whose headers
# contain salts SQLite always randomizes; their logical content is the same every time.
#
# | File                      | Case |
# |---------------------------|------|
# | wal.sqlite (+ -wal, -shm) | WAL mode with 50 rows and a whole table only in the uncheckpointed -wal |
# | wal-checkpointed.sqlite   | WAL mode, fully checkpointed, no sidecars on disk |
# | strict.sqlite             | STRICT tables, including STRICT + WITHOUT ROWID and an ANY column |
# | without-rowid.sqlite      | WITHOUT ROWID keys with a NOCASE collation and a DESC key column |
# | views.sqlite              | Views: filtered, duplicate column names, and one referencing a dropped table |
# | virtual-tables.sqlite     | FTS5, R*Tree (each only if sqlite3 has it), and a vec0 table whose module isn't available |
# | generated-columns.sqlite  | VIRTUAL and STORED generated columns, one indexed |
# | foreign-keys.sqlite       | Composite, self-referencing, implicit-key and deferred foreign keys, plus an orphan row |
# | text-and-blobs.sqlite     | Invalid UTF-8, embedded NUL, empty TEXT vs empty BLOB vs NULL, BLOBs at the inline limit |
# | utf16.sqlite              | A UTF-16le database with non-ASCII and astral-plane text |
# | core-data.sqlite          | A Core Data-style Z* schema (Z_PK, Z_ENT, Z_OPT, Z_METADATA, join table) |
# | empty.sqlite              | A valid database with no tables |
# | zero-bytes.sqlite         | A zero-length file |
# | corrupt.sqlite            | An intact table next to one with a leaf page overwritten by garbage |
#
# The sqlite3 tool's build varies with macOS (macOS 27.0's has no FTS5). Fixtures that need a
# module the tool lacks are left out, with a notice on stderr, and the module is listed in
# SKIPPED-MODULES so the tests that need it are skipped rather than failed.
set -eu

OUT=${1:-"$(dirname "$0")/../Corpus"}
SQLITE=${SQLITE3:-sqlite3}
mkdir -p "$OUT"
cd "$OUT"

# Creates database $1 from the SQL on stdin, removing any previous copy and its sidecars. On
# failure, shows everything sqlite3 printed, since some builds report errors on stdout.
create() {
    rm -f "$1" "$1-wal" "$1-shm" "$1-journal"
    if ! output=$("$SQLITE" -bail "$1" 2>&1); then
        printf 'generate-corpus.sh: sqlite3 failed creating %s:\n%s\n' "$1" "$output" >&2
        exit 1
    fi
}

# Whether sqlite3 has virtual-table module $1; if not, records it in SKIPPED-MODULES.
has_module() {
    if echo "CREATE VIRTUAL TABLE temp.probe USING $1($2);" | "$SQLITE" -bail :memory: >/dev/null 2>&1; then
        return 0
    fi
    echo "generate-corpus.sh: $("$SQLITE" --version | cut -d' ' -f1) has no $1 module; leaving it out of virtual-tables.sqlite" >&2
    echo "$1" >>SKIPPED-MODULES
    return 1
}
rm -f SKIPPED-MODULES

# WAL mode. 100 rows are checkpointed into the main file; 50 more rows and the `late` table
# exist only in the -wal file. Readers that ignore the log (immutable=1) see neither.
rm -f wal.sqlite wal.sqlite-wal wal.sqlite-shm
"$SQLITE" -bail wal.sqlite >/dev/null <<'SQL'
PRAGMA journal_mode = WAL;
CREATE TABLE items (id INTEGER PRIMARY KEY, label TEXT NOT NULL, added_in TEXT NOT NULL);
WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 100)
INSERT INTO items SELECT x, 'item ' || x, 'main file' FROM c;
SQL
"$SQLITE" -bail wal.sqlite >/dev/null <<'SQL'
.dbconfig no_ckpt_on_close on
PRAGMA wal_autocheckpoint = 0;
WITH RECURSIVE c(x) AS (SELECT 101 UNION ALL SELECT x + 1 FROM c WHERE x < 150)
INSERT INTO items SELECT x, 'item ' || x, 'write-ahead log' FROM c;
CREATE TABLE late (note TEXT);
INSERT INTO late VALUES ('only in the write-ahead log');
SQL

# WAL mode with everything checkpointed and no sidecars, like a Core Data store copied
# without its -wal and -shm files. A read-only open can't create the -shm it needs.
create wal-checkpointed.sqlite <<'SQL'
PRAGMA journal_mode = WAL;
CREATE TABLE items (id INTEGER PRIMARY KEY, label TEXT NOT NULL);
INSERT INTO items (label) VALUES ('one'), ('two'), ('three');
SQL
# macOS's SQLite keeps empty sidecars after a clean close (persistent WAL); drop them.
rm -f wal-checkpointed.sqlite-wal wal-checkpointed.sqlite-shm

create strict.sqlite <<'SQL'
CREATE TABLE readings (
    id INTEGER PRIMARY KEY,
    sensor TEXT NOT NULL,
    value REAL,
    raw BLOB,
    extra ANY
) STRICT;
-- REAL columns store 2 as 2.0; ANY keeps every storage class exactly, including '42' as TEXT.
INSERT INTO readings VALUES
    (1, 'a', 1.5, x'00', 42),
    (2, 'b', 2, NULL, '42'),
    (3, 'c', NULL, x'', 4.25),
    (4, 'd', -3.5, NULL, x'CAFE'),
    (5, 'e', 0, NULL, NULL);
CREATE TABLE tags (name TEXT PRIMARY KEY, uses INT NOT NULL) STRICT, WITHOUT ROWID;
INSERT INTO tags VALUES ('red', 3), ('green', 1), ('blue', 2);
SQL

create without-rowid.sqlite <<'SQL'
-- The key's NOCASE collation decides both the order and the keyset comparisons.
CREATE TABLE settings (key TEXT PRIMARY KEY COLLATE NOCASE, value) WITHOUT ROWID;
INSERT INTO settings VALUES
    ('beta', 2), ('Alpha', 1), ('delta', 4), ('Gamma', 3), ('epsilon', 5),
    ('Zeta', 6), ('eta', 7), ('Theta', 8), ('iota', 9), ('Kappa', 10);
-- A DESC column in the key: the b-tree is ordered (day ASC, seq DESC).
CREATE TABLE log (day TEXT, seq INTEGER, note TEXT, PRIMARY KEY (day, seq DESC)) WITHOUT ROWID;
WITH RECURSIVE
    d(day) AS (VALUES ('2026-01-01'), ('2026-01-02'), ('2026-01-03')),
    s(seq) AS (SELECT 1 UNION ALL SELECT seq + 1 FROM s WHERE seq < 30)
INSERT INTO log SELECT day, seq, day || '#' || seq FROM d, s;
SQL

create views.sqlite <<'SQL'
CREATE TABLE t (id INTEGER PRIMARY KEY, a TEXT, b INTEGER);
WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 25)
INSERT INTO t SELECT x, 'row ' || x, x * 10 FROM c;
CREATE VIEW evens AS SELECT * FROM t WHERE id % 2 = 0;
-- SQLite names the second `a` "a:1" and the expression "b * 2".
CREATE VIEW duplicate_names AS SELECT a, a, b * 2 FROM t;
CREATE TABLE gone (x);
CREATE VIEW broken AS SELECT x FROM gone;
DROP TABLE gone;
SQL

{
    if has_module fts5 x; then
        cat <<'SQL'
CREATE VIRTUAL TABLE docs USING fts5(title, body);
WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 20)
INSERT INTO docs SELECT 'Document ' || x, 'Body text number ' || x || ' about ' ||
    CASE x % 3 WHEN 0 THEN 'tables' WHEN 1 THEN 'views' ELSE 'indexes' END FROM c;
SQL
    fi
    if has_module rtree id,a,b; then
        cat <<'SQL'
CREATE VIRTUAL TABLE places USING rtree(id, min_x, max_x, min_y, max_y);
WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 10)
INSERT INTO places SELECT x, x, x + 1, x * 2, x * 2 + 1 FROM c;
SQL
    fi
    cat <<'SQL'
-- A table made by an extension Tablet can't load (sqlite-vec), as found in real databases.
-- Some sqlite3 builds turn on defensive mode, which forbids writing the schema.
.dbconfig defensive off
PRAGMA writable_schema = ON;
INSERT INTO sqlite_schema (type, name, tbl_name, rootpage, sql) VALUES
    ('table', 'embeddings', 'embeddings', 0, 'CREATE VIRTUAL TABLE embeddings USING vec0(embedding float[4])');
PRAGMA writable_schema = OFF;
SQL
} | create virtual-tables.sqlite

create generated-columns.sqlite <<'SQL'
CREATE TABLE people (
    id INTEGER PRIMARY KEY,
    first TEXT NOT NULL,
    last TEXT NOT NULL,
    full_name TEXT GENERATED ALWAYS AS (first || ' ' || last) VIRTUAL,
    initials TEXT AS (substr(first, 1, 1) || substr(last, 1, 1)) STORED,
    profile TEXT,
    age INTEGER AS (json_extract(profile, '$.age')) VIRTUAL
);
CREATE INDEX people_age ON people (age);
INSERT INTO people (first, last, profile) VALUES
    ('Ada', 'Lovelace', '{"age": 36}'),
    ('Grace', 'Hopper', '{"age": 85}'),
    ('Alan', 'Turing', '{"age": 41}'),
    ('Edsger', 'Dijkstra', NULL),
    ('Barbara', 'Liskov', '{"age": 86}'),
    ('Donald', 'Knuth', '{"age": 41}');
SQL

create foreign-keys.sqlite <<'SQL'
PRAGMA foreign_keys = ON;
CREATE TABLE authors (id INTEGER PRIMARY KEY, name TEXT NOT NULL);
CREATE TABLE editions (isbn TEXT, printing INTEGER, PRIMARY KEY (isbn, printing));
CREATE TABLE books (
    id INTEGER PRIMARY KEY,
    title TEXT NOT NULL,
    author_id INTEGER REFERENCES authors ON DELETE CASCADE,
    isbn TEXT,
    printing INTEGER,
    sequel_of INTEGER REFERENCES books (id) ON DELETE SET NULL ON UPDATE CASCADE,
    FOREIGN KEY (isbn, printing) REFERENCES editions (isbn, printing) DEFERRABLE INITIALLY DEFERRED
);
INSERT INTO authors VALUES (1, 'Ursula K. Le Guin'), (2, 'Octavia E. Butler');
INSERT INTO editions VALUES ('978-0441478125', 1), ('978-0441478125', 2), ('978-0446675505', 1);
INSERT INTO books VALUES
    (1, 'The Left Hand of Darkness', 1, '978-0441478125', 2, NULL),
    (2, 'Parable of the Sower', 2, '978-0446675505', 1, NULL),
    (3, 'Parable of the Talents', 2, NULL, NULL, 2);
-- An orphan: written while enforcement was off, as happens in real files.
PRAGMA foreign_keys = OFF;
INSERT INTO books VALUES (4, 'Orphaned Manuscript', 999, NULL, NULL, NULL);
SQL

create text-and-blobs.sqlite <<'SQL'
CREATE TABLE samples (id INTEGER PRIMARY KEY, label TEXT NOT NULL, value);
INSERT INTO samples VALUES
    (1, 'invalid utf-8', CAST(x'48C3A96C6C6FFF80' AS TEXT)),
    (2, 'embedded nul', CAST(x'610062' AS TEXT)),
    (3, 'empty text', ''),
    (4, 'empty blob', x''),
    (5, 'null', NULL),
    (6, 'blob at the inline limit', zeroblob(65536)),
    (7, 'blob over the inline limit', zeroblob(65537)),
    (8, 'combining marks and emoji', 'e' || char(0x301) || ' ' || char(0x1F469, 0x200D, 0x1F4BB)),
    (9, 'long invalid utf-8', CAST(x'FF' || printf('%.600c', 'x') AS TEXT));
SQL

create utf16.sqlite <<'SQL'
PRAGMA encoding = 'UTF-16le';
CREATE TABLE words (id INTEGER PRIMARY KEY, word TEXT);
INSERT INTO words VALUES
    (1, 'naïve'),
    (2, '日本語'),
    (3, char(0x1F44D) || ' astral'),
    (4, printf('%.600c', char(0x00E9)));
SQL

# Core Data names entity tables Z<ENTITY>, attribute columns Z<ATTRIBUTE>, and adds Z_PK,
# Z_ENT and Z_OPT. Dates are REAL seconds since 2001-01-01 in TIMESTAMP columns.
create core-data.sqlite <<'SQL'
CREATE TABLE ZCOMPANY (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER, ZNAME VARCHAR);
CREATE TABLE ZPERSON (
    Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER,
    ZCOMPANY INTEGER, ZBIRTHDATE TIMESTAMP, ZNAME VARCHAR, ZPHOTO BLOB
);
CREATE TABLE ZTAG (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER, ZTITLE VARCHAR);
CREATE TABLE Z_2TAGS (Z_2PEOPLE INTEGER, Z_3TAGS INTEGER, PRIMARY KEY (Z_2PEOPLE, Z_3TAGS));
CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER);
CREATE TABLE Z_METADATA (Z_VERSION INTEGER PRIMARY KEY, Z_UUID VARCHAR(255), Z_PLIST BLOB);
CREATE TABLE Z_MODELCACHE (Z_CONTENT BLOB);
CREATE INDEX ZPERSON_ZCOMPANY_INDEX ON ZPERSON (ZCOMPANY);
CREATE INDEX Z_2TAGS_Z_3TAGS_INDEX ON Z_2TAGS (Z_3TAGS, Z_2PEOPLE);
INSERT INTO Z_PRIMARYKEY VALUES (1, 'Company', 0, 2), (2, 'Person', 0, 5), (3, 'Tag', 0, 2);
INSERT INTO Z_METADATA VALUES (1, '4F1D2C3B-0000-4000-8000-00000000C0DE', CAST('bplist00' AS BLOB) || x'D1010253');
INSERT INTO Z_MODELCACHE VALUES (x'1F8B0800000000000003');
INSERT INTO ZCOMPANY VALUES (1, 1, 1, 'Initech'), (2, 1, 3, 'Globex');
INSERT INTO ZPERSON VALUES
    (1, 2, 1, 2, 336614400.0, 'Peter', NULL),
    (2, 2, 2, 1, 410227200.5, 'Joanna', x'89504E470D0A1A0A'),
    (3, 2, 1, 2, -31536000.0, 'Milton', NULL),
    (4, 2, 4, NULL, NULL, 'Bob', NULL),
    (5, 2, 1, 1, 0.0, 'Samir', NULL);
INSERT INTO ZTAG VALUES (1, 3, 1, 'stapler'), (2, 3, 1, 'TPS');
INSERT INTO Z_2TAGS VALUES (3, 1), (1, 2), (5, 2);
SQL

create empty.sqlite <<'SQL'
PRAGMA page_size = 4096;
VACUUM;
SQL

rm -f zero-bytes.sqlite
: >zero-bytes.sqlite

# Two tables; one leaf page in the middle of `damaged` is overwritten with 0xFF bytes after the
# fact. The schema and `intact` stay readable, and the first rows of `damaged` read fine.
create corrupt.sqlite <<'SQL'
PRAGMA page_size = 4096;
CREATE TABLE intact (id INTEGER PRIMARY KEY, v TEXT);
INSERT INTO intact (v) VALUES ('first'), ('second'), ('third');
CREATE TABLE damaged (id INTEGER PRIMARY KEY, v TEXT);
WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 2000)
INSERT INTO damaged SELECT x, printf('%.100c', char(65 + x % 26)) FROM c;
SQL
# Pages after the two roots belong to `damaged`. Take the first table leaf (type byte 0x0D) from
# the middle of the file on, so the damage comes ~1000 rows in. (dbstat would say this directly,
# but not every sqlite3 build has it.)
pages=$("$SQLITE" corrupt.sqlite "PRAGMA page_count")
page=$((pages / 2))
while [ "$(od -An -tx1 -j $(((page - 1) * 4096)) -N1 corrupt.sqlite | tr -d ' ')" != 0d ]; do
    page=$((page + 1))
    if [ "$page" -gt "$pages" ]; then
        echo "generate-corpus.sh: no table leaf page to corrupt in corrupt.sqlite" >&2
        exit 1
    fi
done
dd if=/dev/zero bs=4096 count=1 2>/dev/null | LC_ALL=C tr '\000' '\377' |
    dd of=corrupt.sqlite bs=4096 seek=$((page - 1)) conv=notrunc 2>/dev/null

echo "Corpus written to $(pwd)"
