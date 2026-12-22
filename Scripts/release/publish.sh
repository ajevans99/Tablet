#!/bin/bash
# Creates the draft GitHub release for a tag with the release files attached; on a rerun, replaces
# the files on the existing draft. It never publishes: review the draft on GitHub and publish it
# yourself, which also starts the Homebrew workflow.
#
#   Scripts/release/publish.sh <tag> <version> <prerelease: true|false> <file>...
#
# Uses gh with GH_TOKEN (contents: write). The notes are CHANGELOG.md's section for the version
# (Scripts/release/release-notes.sh), or GitHub's generated notes if it has none.
set -euo pipefail
# shellcheck source=Scripts/release/common.sh
. "$(dirname "$0")/common.sh"

usage="usage: Scripts/release/publish.sh <tag> <version> <true|false> <file>..."
[ $# -ge 4 ] || die "$usage"
tag=$1
version=$2
prerelease=$3
shift 3
[ "$tag" = "v$version" ] || die "Tag $tag doesn't match version $version."
case $prerelease in true | false) ;; *) die "$usage" ;; esac
for file in "$@"; do
    [ -f "$file" ] || die "$file doesn't exist."
done
if [ -n "${GITHUB_REPOSITORY:-}" ]; then export GH_REPO=$GITHUB_REPOSITORY; fi

mkdir -p "$RELEASE_DIR"
notes=$RELEASE_DIR/release-notes.md
"$(dirname "$0")/release-notes.sh" "$version" >"$notes"

if draft=$(gh release view "$tag" --json isDraft --jq .isDraft 2>/dev/null); then
    [ "$draft" = true ] ||
        die "Release $tag is already published, so it's left alone. To redo it, delete the release (not the tag) and rerun."
    note "Updating the existing draft release for $tag."
    gh release upload "$tag" "$@" --clobber
    edit=(--title "Tablet $version" "--prerelease=$prerelease")
    if [ -s "$notes" ]; then edit+=(--notes-file "$notes"); fi
    gh release edit "$tag" "${edit[@]}" >/dev/null
else
    create=(--draft --verify-tag --title "Tablet $version")
    if [ "$prerelease" = true ]; then create+=(--prerelease); fi
    if [ -s "$notes" ]; then create+=(--notes-file "$notes"); else create+=(--generate-notes); fi
    gh release create "$tag" "${create[@]}" "$@" >/dev/null
fi

url=$(gh release view "$tag" --json url --jq .url)
note "Draft release: $url"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "Draft release for $tag: $url. Review it, then publish it to update Homebrew." >>"$GITHUB_STEP_SUMMARY"
fi
