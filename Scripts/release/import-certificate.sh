#!/bin/bash
# Imports the Developer ID Application certificate into a new keychain and puts that keychain
# first in the search list, so codesign and xcodebuild use it without a password prompt. For CI:
# on your Mac, keep the identity in your login keychain instead.
#
#   Scripts/release/import-certificate.sh <keychain-path>
#
# Reads from the environment: DEVELOPER_ID_CERTIFICATE_P12 (the exported .p12, base64-encoded),
# DEVELOPER_ID_CERTIFICATE_PASSWORD and APPLE_TEAM_ID. Prints keychain=<path> and
# identity=<SHA-1>. Remove the keychain afterwards with `security delete-keychain <keychain-path>`,
# which also takes it out of the search list.
set -euo pipefail
# shellcheck source=Scripts/release/common.sh
. "$(dirname "$0")/common.sh"

[ $# -eq 1 ] || die "usage: Scripts/release/import-certificate.sh <keychain-path>"
keychain=$1
: "${DEVELOPER_ID_CERTIFICATE_P12:?}" "${DEVELOPER_ID_CERTIFICATE_PASSWORD:?}" "${APPLE_TEAM_ID:?}"

# A keychain left behind by an interrupted run on a self-hosted runner.
if [ -e "$keychain" ]; then
    security delete-keychain "$keychain" 2>/dev/null || rm -f "$keychain"
fi

mkdir -p "$(dirname "$keychain")"
p12=$(dirname "$keychain")/developer-id-application.p12
trap 'rm -f "$p12"' EXIT
(
    umask 077
    printf '%s' "$DEVELOPER_ID_CERTIFICATE_P12" | base64 --decode >"$p12"
) || die "DEVELOPER_ID_CERTIFICATE_P12 isn't valid base64. Encode the .p12 with: base64 -i certificate.p12 | pbcopy"

# Nobody needs this password again: the keychain only lives for one job.
password=$(openssl rand -hex 32)
security create-keychain -p "$password" "$keychain"
# Stay unlocked for the job (6 hours), however long notarization takes.
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$p12" -k "$keychain" -f pkcs12 -P "$DEVELOPER_ID_CERTIFICATE_PASSWORD" \
    -T /usr/bin/codesign -T /usr/bin/security >/dev/null ||
    die "Couldn't import the certificate. Check DEVELOPER_ID_CERTIFICATE_PASSWORD, and that the .p12 holds the private key (see docs/release.md#troubleshooting)."
# Lets Apple's tools use the private key without a prompt.
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null

# Search this keychain first, keeping the existing ones.
existing=()
while IFS= read -r line; do
    line=${line#"${line%%[![:space:]]*}"}
    line=${line#\"}
    line=${line%\"}
    if [ -n "$line" ]; then existing+=("$line"); fi
done < <(security list-keychains -d user)
security list-keychains -d user -s "$keychain" ${existing[@]+"${existing[@]}"}

# Signing needs Apple's intermediate certificate to build the chain. Machines with Xcode usually
# have it already; on a fresh one, fetch it from Apple.
if ! security find-certificate -c "Developer ID Certification Authority" >/dev/null 2>&1; then
    note "Fetching Apple's Developer ID intermediate certificate."
    ca=$(dirname "$keychain")/DeveloperIDG2CA.cer
    curl -fsSL --retry 3 -o "$ca" https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer
    security import "$ca" -k "$keychain" >/dev/null
    rm -f "$ca"
fi

identity=$(developer_id_identity "$APPLE_TEAM_ID" "$keychain")
note "Imported $(developer_id_identities "$keychain" | grep "^$identity " | cut -d ' ' -f 2-)."
echo "keychain=$keychain"
echo "identity=$identity"
