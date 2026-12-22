# Shared helpers for the release scripts. Source it from a script in this directory; don't run it.
# shellcheck shell=bash

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

# Where the scripts put archives, exports and disk images: RELEASE_DIR if set (the release
# workflow sets it under $RUNNER_TEMP), otherwise .build/release, which git ignores.
RELEASE_DIR=${RELEASE_DIR:-$REPO_ROOT/.build/release}

# Prints an error (as a workflow annotation on GitHub Actions) and exits.
die() {
    if [ "${GITHUB_ACTIONS:-}" = true ]; then
        echo "::error::$*" >&2
    else
        echo "error: $*" >&2
    fi
    exit 1
}

note() {
    echo "$*" >&2
}

# Collapsible log sections on GitHub Actions; plain headings elsewhere.
begin_group() {
    if [ "${GITHUB_ACTIONS:-}" = true ]; then echo "::group::$*"; else echo "== $*"; fi
}

end_group() {
    if [ "${GITHUB_ACTIONS:-}" = true ]; then echo "::endgroup::"; fi
}

# Prints the valid "Developer ID Application" identities as "<SHA-1> <name>" lines, optionally
# only those in keychain $1.
developer_id_identities() {
    security find-identity -v -p codesigning ${1:+"$1"} |
        sed -nE 's/^ *[0-9]+\) ([0-9A-F]{40}) "(Developer ID Application: .*)"$/\1 \2/p' |
        sort -u
}

# Prints the team ID of the only team with a Developer ID Application identity, or fails.
detect_team() {
    local teams
    teams=$(developer_id_identities | sed -nE 's/.* \(([A-Z0-9]{10})\)$/\1/p' | sort -u)
    case $(printf '%s' "$teams" | grep -c . || true) in
    1) printf '%s\n' "$teams" ;;
    0) die "No valid Developer ID Application identity in your keychains; see docs/release.md." ;;
    *) die "Developer ID Application identities for several teams ($(echo "$teams" | tr '\n' ' ')); pass --team." ;;
    esac
}

# Prints the SHA-1 of team $1's Developer ID Application identity, looking only in keychain $2 if
# given. With several (after renewing the certificate), uses the first and says so.
developer_id_identity() {
    local team=$1 keychain=${2:-} matches
    matches=$(developer_id_identities "$keychain" | grep -F "($team)" || true)
    [ -n "$matches" ] || die "No valid Developer ID Application identity for team $team${keychain:+ in $keychain}."
    if [ "$(printf '%s\n' "$matches" | wc -l)" -gt 1 ]; then
        note "Several Developer ID Application identities for team $team; using the first:"
        note "$matches"
    fi
    printf '%s\n' "$matches" | head -n 1 | cut -d ' ' -f 1
}
