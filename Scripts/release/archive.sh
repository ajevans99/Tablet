#!/bin/bash
# Archives Tablet (Release) signed with a Developer ID Application certificate, then exports the
# app with Config/ExportOptions-DeveloperID.plist.
#
#   Scripts/release/archive.sh [--team TEAM_ID] [--build-number N] [--derived-data DIR]
#
# Writes $RELEASE_DIR/Tablet.xcarchive and $RELEASE_DIR/export/Tablet.app (RELEASE_DIR defaults
# to .build/release). The team is --team, else APPLE_TEAM_ID, else the only team with a Developer
# ID Application identity in your keychains. --build-number sets CURRENT_PROJECT_VERSION
# (CFBundleVersion); without it the value in Config/Project.xcconfig is used. Derived data goes in
# .build/ReleaseDerivedData unless --derived-data says otherwise.
#
# Signing settings are passed on the command line, so they win over Config/Signing.xcconfig and
# any Config/Local.xcconfig.
set -euo pipefail
# shellcheck source=Scripts/release/common.sh
. "$(dirname "$0")/common.sh"

usage="usage: Scripts/release/archive.sh [--team TEAM_ID] [--build-number N] [--derived-data DIR]"
team=${APPLE_TEAM_ID:-}
build_number=
derived_data=$REPO_ROOT/.build/ReleaseDerivedData
while [ $# -gt 0 ]; do
    case $1 in
    --team) team=${2:?$usage}; shift 2 ;;
    --build-number) build_number=${2:?$usage}; shift 2 ;;
    --derived-data) derived_data=${2:?$usage}; shift 2 ;;
    *) die "$usage" ;;
    esac
done
[ -n "$team" ] || team=$(detect_team)
[[ $team =~ ^[A-Z0-9]{10}$ ]] || die "\"$team\" isn't a team ID (10 letters and digits)."
[ -z "$build_number" ] || [[ $build_number =~ ^[1-9][0-9]*$ ]] ||
    die "--build-number must be a positive integer, not \"$build_number\"."
if [ -f "$REPO_ROOT/Config/Local.xcconfig" ]; then
    ! grep -Eq '^[[:space:]]*PRODUCT_BUNDLE_IDENTIFIER[[:space:]]*=' "$REPO_ROOT/Config/Local.xcconfig" ||
        die "Config/Local.xcconfig sets PRODUCT_BUNDLE_IDENTIFIER, which the Quick Look extension's ID can't follow. Set TABLET_BUNDLE_IDENTIFIER instead (see Config/Local.xcconfig.example)."
    note "Note: Config/Local.xcconfig exists. Its signing settings are overridden here, but any other setting in it (a bundle ID, say) still applies."
fi

archive=$RELEASE_DIR/Tablet.xcarchive
export_dir=$RELEASE_DIR/export
rm -rf "$archive" "$export_dir"
mkdir -p "$RELEASE_DIR"

settings=(
    CODE_SIGN_STYLE=Manual
    "CODE_SIGN_IDENTITY=Developer ID Application"
    "DEVELOPMENT_TEAM=$team"
    PROVISIONING_PROFILE_SPECIFIER=
    OTHER_CODE_SIGN_FLAGS=--timestamp
    TABLET_RELEASE_CHANNEL=direct
)
if [ -n "$build_number" ]; then settings+=("CURRENT_PROJECT_VERSION=$build_number"); fi

begin_group "Archive"
xcodebuild archive \
    -project "$REPO_ROOT/Tablet.xcodeproj" -scheme Tablet -configuration Release \
    -destination 'generic/platform=macOS' -archivePath "$archive" \
    -derivedDataPath "$derived_data" -onlyUsePackageVersionsFromResolvedFile \
    -quiet "${settings[@]}"
end_group

# The repository's export options plus the team, so a keychain with Developer ID identities for
# several teams can't pick the wrong one.
options=$RELEASE_DIR/ExportOptions-DeveloperID.plist
cp "$REPO_ROOT/Config/ExportOptions-DeveloperID.plist" "$options"
/usr/libexec/PlistBuddy -c "Delete :teamID" "$options" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :teamID string $team" "$options"

begin_group "Export"
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$export_dir" \
    -exportOptionsPlist "$options" -quiet
end_group

[ -d "$export_dir/Tablet.app" ] || die "The export didn't produce $export_dir/Tablet.app."
note "Exported $export_dir/Tablet.app"
