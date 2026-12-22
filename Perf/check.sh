#!/bin/bash
# Local performance regression check against Tablet's two budgets:
#
#   1. Open a 10 GB database in under a second: launch → first rows on screen, cold page cache,
#      worst of 5 runs, on large.sqlite.
#   2. No scroll hitches on a million rows: median hitch time of 3 runs under 5 ms per second of
#      scrolling (Apple's "good" range) at 6,000 and 20,000 pt/s on the 1M-row `events` table of
#      million.sqlite. The median tolerates one run with an isolated dropped frame from system
#      noise; a real regression (the spike's first grid measured 26.5 ms/s) fails every run.
#
#   Perf/check.sh            # build Release, generate missing fixtures, run both checks
#   Perf/check.sh --quick    # open million.sqlite (431 MB) instead of the 10 GB file
#
# This isn't a CI step: it launches the app on a real display, and the 10 GB fixture needs a few
# minutes and ~11 GB of disk to generate (once). Run it on an otherwise idle Mac before merging
# changes to opening, paging or the grid. Windows will open and close on their own; don't touch
# the mouse while it runs. Set APP=/path/to/Tablet.app to skip the build. The output is also
# saved in Perf/Results/. Exits 1 if a budget is missed.
set -euo pipefail
cd "$(dirname "$0")/.."

quick=no
case "${1:-}" in
--quick) quick=yes ;;
"") ;;
*)
    echo "usage: Perf/check.sh [--quick]" >&2
    exit 2
    ;;
esac

if [ -z "${APP:-}" ]; then
    echo "Building Release…"
    xcodebuild -project Tablet.xcodeproj -scheme Tablet -configuration Release \
        -derivedDataPath .build/DerivedData -onlyUsePackageVersionsFromResolvedFile -quiet build
    APP=.build/DerivedData/Build/Products/Release/Tablet.app
fi

if [ "$quick" = yes ]; then
    Perf/generate.sh
    open_database=Perf/Fixtures/million.sqlite
else
    Perf/generate.sh large
    open_database=Perf/Fixtures/large.sqlite
fi

mkdir -p Perf/Results
log="Perf/Results/check-$(date +%Y%m%d-%H%M%S).txt"
revision="$(git rev-parse --short HEAD)$(git diff --quiet HEAD -- || echo '+dirty')"
{
    echo "Tablet perf check at $revision on $(sysctl -n hw.model), macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
    if [ "$quick" = yes ]; then
        echo "QUICK: opening million.sqlite, so budget 1 isn't measured on a 10 GB file"
    fi
} | tee "$log"

status=0
swift Perf/bench.swift open "$APP" "$open_database" --runs 5 --cold | tee -a "$log" || status=1
swift Perf/bench.swift scroll "$APP" Perf/Fixtures/million.sqlite --table events --speeds 6000,20000 --seconds 8 --repeat 3 |
    tee -a "$log" || status=1

if [ "$status" -eq 0 ]; then
    echo "All budgets met. Results: $log" | tee -a "$log"
else
    echo "A budget was missed. Results: $log" | tee -a "$log"
fi
exit "$status"
