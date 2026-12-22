#!/bin/bash
# Packs Tablet.app into a compressed disk image with a link to /Applications, and signs the image
# with the team's Developer ID Application identity and a secure timestamp.
#
#   Scripts/release/make-dmg.sh [--team TEAM_ID] [--keychain PATH] <Tablet.app> <Tablet-X.Y.Z.dmg>
#
# The team is --team, else APPLE_TEAM_ID, else the only team with a Developer ID Application
# identity in your keychains; --keychain looks for the identity only in that keychain (CI passes
# its temporary one). Notarize the app before packing it, so its stapled ticket is in the image,
# then notarize the image too (Scripts/release/notarize.sh).
set -euo pipefail
# shellcheck source=Scripts/release/common.sh
. "$(dirname "$0")/common.sh"

usage="usage: Scripts/release/make-dmg.sh [--team TEAM_ID] [--keychain PATH] <Tablet.app> <Tablet.dmg>"
team=${APPLE_TEAM_ID:-}
keychain=
while [ $# -gt 2 ]; do
    case $1 in
    --team) team=${2:?$usage}; shift 2 ;;
    --keychain) keychain=${2:?$usage}; shift 2 ;;
    *) die "$usage" ;;
    esac
done
[ $# -eq 2 ] || die "$usage"
app=${1%/}
dmg=$2
[ -d "$app" ] || die "$app doesn't exist."
case $dmg in *.dmg) ;; *) die "$usage" ;; esac
[ -n "$team" ] || team=$(detect_team)
identity=$(developer_id_identity "$team" "$keychain")
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")
bundle_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Contents/Info.plist")

root=$RELEASE_DIR/dmg-root
rm -rf "$root"
mkdir -p "$root" "$(dirname "$dmg")"
ditto "$app" "$root/Tablet.app"
ln -s /Applications "$root/Applications"

# hdiutil sometimes fails with "Resource busy" on CI runners; a retry gets past it.
for attempt in 1 2 3; do
    rm -f "$dmg"
    if hdiutil create -volname "Tablet $version" -srcfolder "$root" -format UDZO \
        -imagekey zlib-level=9 -quiet "$dmg"; then
        break
    fi
    [ "$attempt" -lt 3 ] || die "hdiutil couldn't create $dmg."
    note "hdiutil create failed; retrying in 10 seconds."
    sleep 10
done
rm -rf "$root"

codesign --sign "$identity" --timestamp --identifier "$bundle_id.dmg" ${keychain:+--keychain "$keychain"} "$dmg"
codesign --verify --strict --verbose=2 "$dmg"
note "Made $dmg ($(du -h "$dmg" | cut -f 1 | tr -d ' '))."
