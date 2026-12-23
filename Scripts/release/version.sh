#!/bin/bash
# Checks a release tag against MARKETING_VERSION in Config/Project.xcconfig, which is the source of
# truth for the version, and prints the release's details as key=value lines (the format of
# $GITHUB_OUTPUT).
#
#   Scripts/release/version.sh v0.1.0        # a release: the tag must match MARKETING_VERSION
#   Scripts/release/version.sh v0.2.0-rc.1   # a prerelease of 0.2.0
#   Scripts/release/version.sh               # no tag: a dry run of the current version
#
# Prints tag, version (MAJOR.MINOR.PATCH plus any prerelease suffix, used in file names),
# marketing_version (MAJOR.MINOR.PATCH, the app's CFBundleShortVersionString) and prerelease
# (true or false).
set -euo pipefail
# shellcheck source=Scripts/release/common.sh
. "$(dirname "$0")/common.sh"

[ $# -le 1 ] || die "usage: Scripts/release/version.sh [vMAJOR.MINOR.PATCH[-PRERELEASE]]"
tag=${1:-}

xcconfig=$REPO_ROOT/Config/Project.xcconfig
values=$(sed -nE 's/^[[:space:]]*MARKETING_VERSION[[:space:]]*=[[:space:]]*([^[:space:]]*)[[:space:]]*$/\1/p' "$xcconfig")
[ "$(printf '%s\n' "$values" | grep -c .)" -eq 1 ] ||
    die "Config/Project.xcconfig must set MARKETING_VERSION exactly once, unconditionally."
marketing_version=$values
[[ $marketing_version =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    die "MARKETING_VERSION in Config/Project.xcconfig is \"$marketing_version\"; it must be MAJOR.MINOR.PATCH, such as 0.1.0."

if [ -z "$tag" ]; then
    version=$marketing_version
    prerelease=false
    note "No tag: a dry run of $version."
else
    [[ $tag =~ ^v((0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*))(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$ ]] ||
        die "Tag \"$tag\" isn't a release tag. Use vMAJOR.MINOR.PATCH, optionally with a prerelease suffix: v1.2.0 or v1.2.0-rc.1."
    core=${BASH_REMATCH[1]}
    [ "$core" = "$marketing_version" ] ||
        die "Tag $tag is for $core, but MARKETING_VERSION in Config/Project.xcconfig is $marketing_version. Bump MARKETING_VERSION and tag that commit, or fix the tag."
    version=${tag#v}
    if [ "$version" = "$core" ]; then prerelease=false; else prerelease=true; fi
    note "Tag $tag: version $version, prerelease $prerelease."
fi

echo "tag=$tag"
echo "version=$version"
echo "marketing_version=$marketing_version"
echo "prerelease=$prerelease"
