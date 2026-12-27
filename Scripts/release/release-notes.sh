#!/bin/bash
# Prints the release notes for a version from CHANGELOG.md (Keep a Changelog format): the body of
# its "## [X.Y.Z] - YYYY-MM-DD" section, without the heading or link definitions. A prerelease
# such as 0.2.0-rc.1 with no section of its own gets the 0.2.0 section. Prints nothing if there's
# no section, so the caller can fall back to GitHub's generated notes.
#
#   Scripts/release/release-notes.sh <version> [CHANGELOG.md]
set -euo pipefail
# shellcheck source=Scripts/release/common.sh
. "$(dirname "$0")/common.sh"

[ $# -ge 1 ] && [ $# -le 2 ] || die "usage: Scripts/release/release-notes.sh <version> [CHANGELOG.md]"
version=$1
changelog=${2:-$REPO_ROOT/CHANGELOG.md}

# Prints the trimmed body of the "## [$1]" (or "## $1") section.
section() {
    awk -v v="$1" '
        function is_heading(line) {
            return line == "## [" v "]" || index(line, "## [" v "] ") == 1 ||
                line == "## " v || index(line, "## " v " ") == 1
        }
        /^## / {
            if (inside) exit
            if (is_heading($0)) { inside = 1; next }
        }
        !inside { next }
        /^\[.*\]: / { next }
        { lines[++n] = $0 }
        END {
            first = 1
            while (first <= n && lines[first] ~ /^[ \t\r]*$/) first++
            last = n
            while (last >= first && lines[last] ~ /^[ \t\r]*$/) last--
            for (i = first; i <= last; i++) print lines[i]
        }' "$changelog"
}

# Joins the lines that the changelog wraps, because GitHub shows every line break in release notes.
unwrap() {
    awk '
        /^[ \t]*```/ { code = !code }
        !code && previous != "" && previous !~ /^#/ && $0 != "" &&
            !/^[ \t]*([-*+>][ \t]|[0-9]+\.[ \t]|[#|]|```)/ {
            sub(/^[ \t]+/, "")
            printf " %s", $0
            previous = $0
            next
        }
        NR > 1 { print "" }
        { printf "%s", $0; previous = $0 }
        END { print "" }'
}

if [ ! -f "$changelog" ]; then
    note "No $(basename "$changelog"), so no release notes from it."
    exit 0
fi
notes=$(section "$version")
if [ -z "$notes" ] && [ "${version%%-*}" != "$version" ]; then
    notes=$(section "${version%%-*}")
fi
if [ -z "$notes" ]; then
    note "$(basename "$changelog") has no section for $version."
    exit 0
fi
unwrap <<<"$notes"
