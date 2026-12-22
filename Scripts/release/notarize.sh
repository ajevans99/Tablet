#!/bin/bash
# Notarizes Tablet.app or a Tablet disk image with notarytool, waits for Apple's verdict, and
# staples the ticket to it. If Apple rejects it, prints the notarization log, which says why.
#
#   Scripts/release/notarize.sh <Tablet.app | Tablet-X.Y.Z.dmg>
#
# Credentials come from the environment, either
#   - an App Store Connect API key, as the release workflow uses: ASC_KEY_ID, ASC_ISSUER_ID and
#     ASC_KEY_P8 (the AuthKey_<key id>.p8 file, base64-encoded), or
#   - NOTARY_KEYCHAIN_PROFILE, the name of credentials saved in your keychain with
#     `xcrun notarytool store-credentials`.
# Uploads, results and logs go in $RELEASE_DIR/notarization (default .build/release).
set -euo pipefail
# shellcheck source=Scripts/release/common.sh
. "$(dirname "$0")/common.sh"

usage="usage: Scripts/release/notarize.sh <Tablet.app | Tablet.dmg>"
[ $# -eq 1 ] || die "$usage"
target=${1%/}
[ -e "$target" ] || die "$target doesn't exist."
name=$(basename "$target")
work=$RELEASE_DIR/notarization
mkdir -p "$work"

if [ -n "${ASC_KEY_ID:-}${ASC_ISSUER_ID:-}${ASC_KEY_P8:-}" ]; then
    [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ] && [ -n "${ASC_KEY_P8:-}" ] ||
        die "Set all of ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_P8."
    key=$work/AuthKey_$ASC_KEY_ID.p8
    trap 'rm -f "$key"' EXIT
    (
        umask 077
        case $ASC_KEY_P8 in
        -----BEGIN*) printf '%s\n' "$ASC_KEY_P8" ;;
        *) printf '%s' "$ASC_KEY_P8" | base64 --decode ;;
        esac >"$key"
    ) || die "ASC_KEY_P8 isn't valid base64. Encode the key with: base64 -i AuthKey_<key id>.p8 | pbcopy"
    grep -q -- "-----BEGIN PRIVATE KEY-----" "$key" ||
        die "ASC_KEY_P8 doesn't decode to a .p8 private key."
    auth=(--key "$key" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
elif [ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]; then
    auth=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
else
    die "No notarization credentials: set ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_P8, or NOTARY_KEYCHAIN_PROFILE. See docs/release.md."
fi

# notarytool takes a zip, disk image or installer package, not a bare app bundle.
case $target in
*.app)
    upload=$work/${name%.app}.zip
    rm -f "$upload"
    ditto -c -k --keepParent "$target" "$upload"
    ;;
*.dmg) upload=$target ;;
*) die "$usage" ;;
esac

result=$work/$name-submission.json
log=$work/$name-log.json
rm -f "$result" "$log"
note "Submitting $name for notarization and waiting for the result (usually a few minutes)."
xcrun notarytool submit "$upload" "${auth[@]}" --wait --timeout 2h --output-format json >"$result" || true
cat "$result" >&2
echo >&2
id=$(plutil -extract id raw -o - "$result" 2>/dev/null || true)
verdict=$(plutil -extract status raw -o - "$result" 2>/dev/null || true)

if [ -n "$id" ]; then
    xcrun notarytool log "$id" "${auth[@]}" "$log" >/dev/null 2>&1 || note "Couldn't fetch the notarization log for submission $id."
fi
if [ "$verdict" != Accepted ]; then
    if [ -s "$log" ]; then
        note "Notarization log:"
        cat "$log" >&2
    fi
    die "Notarization of $name failed with status ${verdict:-unknown}${id:+ (submission $id)}. The log above says why; see docs/release.md#troubleshooting."
fi
if [ -s "$log" ]; then
    begin_group "Notarization log for $name"
    cat "$log"
    end_group
fi

# The ticket can take a moment to reach Apple's CDN after acceptance.
for attempt in 1 2 3 4 5; do
    if xcrun stapler staple "$target"; then break; fi
    [ "$attempt" -lt 5 ] || die "Couldn't staple the notarization ticket to $name."
    note "Stapling failed; retrying in 20 seconds."
    sleep 20
done
xcrun stapler validate "$target"
note "Notarized and stapled $target."
