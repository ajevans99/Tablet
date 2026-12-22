#!/bin/bash
# Checks that Tablet.app, or a Tablet disk image and the app inside it, is ready to distribute:
# a valid Developer ID signature from the expected team with a secure timestamp and, for the app,
# the hardened runtime, the App Sandbox and no get-task-allow entitlement.
#
#   Scripts/release/verify-signature.sh [options] <Tablet.app | Tablet-X.Y.Z.dmg>
#
#   --team TEAM_ID      the team that must have signed it (default: APPLE_TEAM_ID, else the only
#                       team with a Developer ID Application identity in your keychains)
#   --version X.Y.Z     the app's CFBundleShortVersionString must match
#   --build-number N    the app's CFBundleVersion must match
#   --notarized         also require a stapled notarization ticket and Gatekeeper's approval
#                       (spctl) as notarized
#
# Works on any Mac without credentials, so you can also check a download with it.
set -euo pipefail
# shellcheck source=Scripts/release/common.sh
. "$(dirname "$0")/common.sh"

usage="usage: Scripts/release/verify-signature.sh [--team TEAM_ID] [--version X.Y.Z] [--build-number N] [--notarized] <Tablet.app | Tablet.dmg>"
team=${APPLE_TEAM_ID:-}
version=
build_number=
notarized=false
while [ $# -gt 1 ]; do
    case $1 in
    --team) team=${2:?$usage}; shift 2 ;;
    --version) version=${2:?$usage}; shift 2 ;;
    --build-number) build_number=${2:?$usage}; shift 2 ;;
    --notarized) notarized=true; shift ;;
    *) die "$usage" ;;
    esac
done
[ $# -eq 1 ] || die "$usage"
target=${1%/}
[ -e "$target" ] || die "$target doesn't exist."
[ -n "$team" ] || team=$(detect_team)

# Sets $info to codesign's description of $1 and checks who signed it, and when.
check_signer() {
    info=$(codesign --display --verbose=4 "$1" 2>&1) || die "$1 isn't signed: $info"
    grep -Eq "^Authority=Developer ID Application: .+ \($team\)$" <<<"$info" ||
        die "$1 isn't signed with a Developer ID Application certificate of team $team."
    if ! grep -qx "Authority=Developer ID Certification Authority" <<<"$info" ||
        ! grep -qx "Authority=Apple Root CA" <<<"$info"; then
        die "$1's certificate chain doesn't lead to Apple's Developer ID authority."
    fi
    grep -qx "TeamIdentifier=$team" <<<"$info" || die "$1's TeamIdentifier isn't $team."
    grep -q "^Timestamp=" <<<"$info" || die "$1 has no secure timestamp (sign with --timestamp)."
    grep -E "^(Identifier|Authority|TeamIdentifier|Timestamp|CodeDirectory)" <<<"$info" | sed 's/^/  /' >&2
}

# Prints the value element (such as <true/>) of entitlement $1 in $entitlements, or nothing.
entitlement() {
    awk -v key="<key>$1</key>" '$1 == key { getline; print $1; exit }' <<<"$entitlements"
}

# Requires Gatekeeper to accept $1 as notarized; $2... are the spctl options for its type.
check_gatekeeper() {
    local path=$1 assessment line
    shift
    xcrun stapler validate -q "$path" || die "$path has no valid stapled notarization ticket."
    assessment=$(spctl --assess "$@" --verbose=2 "$path" 2>&1) || die "Gatekeeper rejects $path: $assessment"
    grep -q "source=Notarized Developer ID" <<<"$assessment" ||
        die "Gatekeeper accepts $path, but not as notarized: $assessment"
    while IFS= read -r line; do note "  $line"; done <<<"$assessment"
}

check_app() {
    local app=$1 plist value
    note "Checking $app"
    codesign --verify --deep --strict --verbose=2 "$app" 2>&1 | sed 's/^/  /' >&2
    check_signer "$app"
    grep -Eq "^CodeDirectory .*flags=0x[0-9a-f]+\(([a-z-]+,)*runtime(,[a-z-]+)*\)" <<<"$info" ||
        die "$app doesn't use the hardened runtime."

    entitlements=$(codesign --display --entitlements - --xml "$app" 2>/dev/null | plutil -convert xml1 -o - -) ||
        die "Couldn't read $app's entitlements."
    [ "$(entitlement com.apple.security.app-sandbox)" = "<true/>" ] ||
        die "$app doesn't have the App Sandbox entitlement."
    [ -z "$(entitlement com.apple.security.get-task-allow)" ] ||
        die "$app has the get-task-allow entitlement: it's a development build, which notarization rejects."

    plist=$app/Contents/Info.plist
    if [ -n "$version" ]; then
        value=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$plist")
        [ "$value" = "$version" ] || die "$app is version $value, not $version."
    fi
    if [ -n "$build_number" ]; then
        value=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$plist")
        [ "$value" = "$build_number" ] || die "$app is build $value, not $build_number."
    fi

    if $notarized; then check_gatekeeper "$app" --type execute; fi
}

check_dmg() {
    local dmg=$1 attached mount
    note "Checking $dmg"
    codesign --verify --strict --verbose=2 "$dmg" 2>&1 | sed 's/^/  /' >&2
    check_signer "$dmg"
    if $notarized; then check_gatekeeper "$dmg" --type open --context context:primary-signature; fi

    attached=$(hdiutil attach -nobrowse -readonly -noautoopen -plist "$dmg") || die "Couldn't mount $dmg."
    mount=$(awk '/<key>mount-point<\/key>/ {
        getline; sub(/^[[:space:]]*<string>/, ""); sub(/<\/string>[[:space:]]*$/, ""); print; exit
    }' <<<"$attached")
    [ -d "$mount" ] || die "Couldn't find where $dmg was mounted."
    # shellcheck disable=SC2064 # expand $mount now
    trap "hdiutil detach -quiet '$mount' || hdiutil detach -quiet -force '$mount'" EXIT
    [ -d "$mount/Tablet.app" ] || die "$dmg doesn't contain Tablet.app."
    [ "$(readlink "$mount/Applications" || true)" = /Applications ] ||
        die "$dmg doesn't contain a link to /Applications."
    check_app "$mount/Tablet.app"
}

case $target in
*.app) check_app "$target" ;;
*.dmg) check_dmg "$target" ;;
*) die "$usage" ;;
esac
if $notarized; then state="signed and notarized"; else state="signed (notarization not checked)"; fi
note "OK: $target is $state."
