#!/bin/sh
# Generates the test databases for the performance harness and the sandbox experiments.
#
#   Perf/generate.sh            # million-row and sidecar fixtures (a few seconds)
#   Perf/generate.sh large      # also the ~10 GB database (a few minutes, needs ~11 GB free)
#
# Output goes to Perf/Fixtures (ignored by git). Uses only the sqlite3 command-line tool.
set -eu

cd "$(dirname "$0")"
OUT=${TABLET_FIXTURES:-Fixtures}
mkdir -p "$OUT"
SQLITE=${SQLITE3:-sqlite3}

fast_pragmas="PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF; PRAGMA cache_size=-262144; PRAGMA temp_store=MEMORY;"

million() {
    db="$OUT/million.sqlite"
    [ -f "$db" ] && { echo "exists: $db"; return; }
    echo "generating $db"
    rm -f "$db.tmp"
    "$SQLITE" "$db.tmp" <<SQL
$fast_pragmas
-- One million rows with every storage class. Rowids have gaps (one in every 97 is skipped)
-- so that rowid interpolation is approximate, like a table that has seen deletes.
CREATE TABLE events (
    id INTEGER PRIMARY KEY,
    user_id INTEGER NOT NULL,
    amount REAL,
    name TEXT,
    note TEXT,
    is_active BOOLEAN NOT NULL,
    created_at DATETIME,
    payload BLOB,
    misc
);
WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 1000000)
INSERT INTO events
SELECT
    x + x / 96,
    abs(random()) % 50000,
    CASE WHEN x % 7 = 0 THEN NULL ELSE round((random() % 10000000) / 100.0, 2) END,
    CASE x % 5 WHEN 0 THEN NULL WHEN 1 THEN '' ELSE 'user_' || lower(hex(randomblob(4))) END,
    CASE
        WHEN x % 11 = 0 THEN printf('Line one of a multi-line note %d', x) || char(10) || 'line two' || char(9) || 'tabbed'
        WHEN x % 3 = 0 THEN lower(hex(randomblob(40))) || ' ' || lower(hex(randomblob(200)))
        ELSE substr('Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt', 1, abs(random()) % 90)
    END,
    x % 2,
    datetime(1700000000 + x * 61, 'unixepoch'),
    CASE x % 10
        WHEN 0 THEN randomblob(16 + abs(random()) % 2048)
        -- || yields TEXT, so CAST back to BLOB to keep these binary.
        WHEN 1 THEN CAST(x'89504E470D0A1A0A0000000D49484452' || randomblob(64) AS BLOB)
        WHEN 2 THEN CAST(CAST('%PDF-1.7' AS BLOB) || randomblob(32) AS BLOB)
        ELSE NULL
    END,
    CASE x % 4 WHEN 0 THEN x WHEN 1 THEN x * 1.5 WHEN 2 THEN 'text ' || x ELSE NULL END
FROM c;
CREATE INDEX events_user ON events(user_id);
CREATE INDEX events_created ON events(created_at);

CREATE TABLE customers (
    region TEXT NOT NULL,
    customer_id INTEGER NOT NULL,
    display_name TEXT,
    joined DATE,
    vip BOOL,
    PRIMARY KEY (region, customer_id)
) WITHOUT ROWID;
WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 50000)
INSERT INTO customers
SELECT
    CASE x % 4 WHEN 0 THEN 'north' WHEN 1 THEN 'south' WHEN 2 THEN 'east' ELSE 'west' END,
    x,
    'Customer ' || x,
    date(1600000000 + x * 3600, 'unixepoch'),
    x % 9 = 0
FROM c;

CREATE TABLE "Odd ""Name"" Table" ("select" INTEGER, "a b" TEXT, "rowid" TEXT);
INSERT INTO "Odd ""Name"" Table" VALUES (1, 'quoted identifiers', 'shadowed rowid'), (2, NULL, '');

CREATE VIEW active_events AS SELECT id, user_id, amount, created_at FROM events WHERE is_active;
ANALYZE;
SQL
    mv "$db.tmp" "$db"
}

large() {
    db="$OUT/large.sqlite"
    [ -f "$db" ] && { echo "exists: $db"; return; }
    echo "generating $db (about 10 GB)"
    rm -f "$db.tmp"
    "$SQLITE" "$db.tmp" <<SQL
$fast_pragmas
-- About 8.6 GB of 4 KB attachments plus 1.4 GB of 30 million narrow readings.
CREATE TABLE attachments (id INTEGER PRIMARY KEY, name TEXT, kind TEXT, size INTEGER, data BLOB);
WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 2000000)
INSERT INTO attachments
SELECT x, 'file-' || x || '.bin', CASE x % 3 WHEN 0 THEN 'image' WHEN 1 THEN 'audio' ELSE 'other' END, 4096, randomblob(4096)
FROM c;
CREATE TABLE readings (id INTEGER PRIMARY KEY, sensor INTEGER NOT NULL, value REAL, at INTEGER NOT NULL);
WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 30000000)
INSERT INTO readings SELECT x, x % 1000, (random() % 100000) / 1000.0, 1700000000 + x FROM c;
CREATE INDEX readings_sensor ON readings(sensor);
SQL
    mv "$db.tmp" "$db"
}

# A WAL database whose newest rows exist only in the -wal file: 100 rows in the main file and
# 50 more in the write-ahead log. A reader that ignores the log (immutable=1) sees 100.
wal_fixture() {
    db="$1"
    rm -f "$db" "$db-wal" "$db-shm" "$db-journal"
    "$SQLITE" "$db" "PRAGMA journal_mode=WAL;" \
        "CREATE TABLE items (id INTEGER PRIMARY KEY, label TEXT NOT NULL, added_in TEXT NOT NULL);" \
        "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 100) INSERT INTO items SELECT x, 'item ' || x, 'main file' FROM c;" \
        >/dev/null
    "$SQLITE" "$db" ".dbconfig no_ckpt_on_close on" "PRAGMA wal_autocheckpoint=0;" \
        "WITH RECURSIVE c(x) AS (SELECT 101 UNION ALL SELECT x + 1 FROM c WHERE x < 150) INSERT INTO items SELECT x, 'item ' || x, 'write-ahead log' FROM c;" \
        >/dev/null
}

sidecars() {
    dir="$OUT/sidecars"
    mkdir -p "$dir"
    echo "generating $dir"
    wal_fixture "$dir/wal.sqlite"          # declared extension, -wal and -shm present
    wal_fixture "$dir/wal-noshm.sqlite"    # -wal present, -shm missing
    rm -f "$dir/wal-noshm.sqlite-shm"
    wal_fixture "$dir/wal.tabletdata"      # undeclared extension: no related-item access
    wal_fixture "$dir/wal-noext"           # no extension at all
    # WAL mode with everything checkpointed: no sidecars on disk.
    rm -f "$dir/wal-clean.sqlite"*
    "$SQLITE" "$dir/wal-clean.sqlite" "PRAGMA journal_mode=WAL;" "CREATE TABLE items (id INTEGER PRIMARY KEY, label TEXT);" \
        "INSERT INTO items(label) VALUES ('only row');" >/dev/null
    # macOS's SQLite keeps empty sidecars after a clean close (persistent WAL); drop them.
    rm -f "$dir/wal-clean.sqlite-wal" "$dir/wal-clean.sqlite-shm"
    # Rollback-journal database.
    rm -f "$dir/rollback.db"
    "$SQLITE" "$dir/rollback.db" "CREATE TABLE items (id INTEGER PRIMARY KEY, label TEXT);" \
        "INSERT INTO items(label) VALUES ('rollback journal');"
    ls -l "$dir"
}

million
sidecars
if [ "${1:-}" = "large" ]; then
    large
fi
