#!/bin/bash
# Makes the Mac download: builds Tablet signed with Developer ID, has Apple notarize it, and zips it.
#
#   Scripts/release/mac.sh [--team TEAM_ID] [--build-number N] [--draft]
#
# Writes Tablet-<version>.zip and Tablet-<version>-dSYMs.zip to $RELEASE_DIR/dist (RELEASE_DIR
# defaults to .build/release). --draft also puts them in a draft GitHub release, with the version's
# notes from CHANGELOG.md. Only maintainers can see a draft. Publishing it tags this commit.
#
# This runs on your Mac rather than in CI, so GitHub never holds the certificate. It signs with the
# Developer ID Application certificate in your keychain, and notarizes with the Apple account signed
# in to Xcode > Settings > Apple Accounts. The team is --team, else APPLE_TEAM_ID, else the only
# team with a Developer ID Application identity in your keychains. The build number is the number of
# commits unless you pass one.
set -euo pipefail
# shellcheck source=Scripts/release/common.sh
. "$(dirname "$0")/common.sh"

usage="usage: Scripts/release/mac.sh [--team TEAM_ID] [--build-number N] [--draft]"
team=${APPLE_TEAM_ID:-}
build_number=
draft=false
while [ $# -gt 0 ]; do
    case $1 in
    --team) team=${2:?$usage}; shift 2 ;;
    --build-number) build_number=${2:?$usage}; shift 2 ;;
    --draft) draft=true; shift ;;
    *) die "$usage" ;;
    esac
done
cd "$REPO_ROOT"
scripts=$REPO_ROOT/Scripts/release
[ -n "$team" ] || team=$(detect_team)
[ -n "$build_number" ] || build_number=$(git rev-list --count HEAD)
require_release_xcode

version=$(sed -nE 's/^MARKETING_VERSION *= *([0-9]+\.[0-9]+\.[0-9]+) *$/\1/p' Config/Project.xcconfig)
[ -n "$version" ] || die "Config/Project.xcconfig must set MARKETING_VERSION to a version such as 1.2.0."
tag=v$version
commit=$(git rev-parse HEAD)
notes=$("$scripts/release-notes.sh" "$version")

# Find out now rather than after the build.
if $draft; then
    [ -n "$notes" ] || die "Add a section for $version to CHANGELOG.md. It becomes the release notes."
    [ -z "$(git status --porcelain)" ] || die "Commit your changes first. The release tags the commit it's built from."
    gh api "repos/{owner}/{repo}/commits/$commit" --silent || die "Push ${commit:0:7} first. The release tags it."
    is_draft=$(gh release view "$tag" --json isDraft --jq .isDraft 2>/dev/null || true)
    [ "$is_draft" != false ] || die "$tag is already published. Raise MARKETING_VERSION in Config/Project.xcconfig."
fi

archive=$RELEASE_DIR/Tablet.xcarchive
options=$RELEASE_DIR/ExportOptions-DeveloperID.plist
notarized=$RELEASE_DIR/notarized
unzipped=$RELEASE_DIR/unzipped
dist=$RELEASE_DIR/dist
rm -rf "$notarized" "$unzipped" "$dist"
mkdir -p "$dist"

note "Tablet $version ($build_number) from ${commit:0:7}"
"$scripts/archive.sh" --team "$team" --build-number "$build_number"
expected=(--team "$team" --version "$version" --build-number "$build_number")
"$scripts/verify-signature.sh" "${expected[@]}" "$RELEASE_DIR/export/Tablet.app"

begin_group "Notarize"
plutil -replace destination -string upload "$options"
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" \
    -allowProvisioningUpdates -quiet 2> >(grep -v ' Progress ' >&2)
# This fails until Apple has finished, usually within a few minutes.
attempts=60
until result=$(xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$notarized" 2>&1); do
    attempts=$((attempts - 1))
    [ "$attempts" -gt 0 ] || die "Apple hasn't notarized the app. Xcode says: $result"
    note "Waiting for Apple…"
    sleep 30
done
end_group

ditto -c -k --norsrc --noextattr --keepParent "$notarized/Tablet.app" "$dist/Tablet-$version.zip"
ditto -c -k --norsrc --noextattr --keepParent "$archive/dSYMs" "$dist/Tablet-$version-dSYMs.zip"

# Check what people get: the app as it comes out of the zip.
ditto -x -k "$dist/Tablet-$version.zip" "$unzipped"
"$scripts/verify-signature.sh" "${expected[@]}" --notarized "$unzipped/Tablet.app"
note "Made $dist/Tablet-$version.zip"

if $draft; then
    [ -z "$is_draft" ] || gh release delete "$tag" --yes
    gh release create "$tag" --draft --target "$commit" --title "Tablet $version" \
        --notes-file - "$dist"/*.zip <<<"$notes"
    note "That's a draft, and it's private. When you publish it, Homebrew has it within the hour."
fi
