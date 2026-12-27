# Shared helpers for the release scripts. Source it from a script in this directory; don't run it.
# shellcheck shell=bash

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

# Where the scripts put archives, exports and downloads: RELEASE_DIR if set, otherwise
# .build/release, which git ignores.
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

# Refuses to run with a beta Xcode: App Store Connect rejects its builds, and downloads shouldn't
# depend on a beta SDK either. A beta's build number ends in a lowercase letter: 27C5035i, where a
# release is 27A9275.
require_release_xcode() {
    local build
    build=$(xcodebuild -version | awk '/Build version/ { print $3 }')
    [[ ! $build =~ [a-z]$ ]] ||
        die "Xcode $build is a beta. Set DEVELOPER_DIR to a release, such as /Applications/Xcode.app/Contents/Developer."
}

# Prints the team ID of the only team with a Developer ID Application identity, or fails.
detect_team() {
    local teams
    teams=$(security find-identity -v -p codesigning |
        sed -nE 's/^.*"Developer ID Application: .* \(([A-Z0-9]{10})\)"$/\1/p' | sort -u)
    case $(printf '%s' "$teams" | grep -c . || true) in
    1) printf '%s\n' "$teams" ;;
    0) die "No valid Developer ID Application identity in your keychains; see docs/release.md." ;;
    *) die "Developer ID Application identities for several teams ($(echo "$teams" | tr '\n' ' ')); pass --team." ;;
    esac
}
