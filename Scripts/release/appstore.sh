#!/bin/bash
# Archives Tablet for the App Store and exports a package for each platform.
#
#   Scripts/release/appstore.sh [--team TEAM_ID] [--build-number N] [--upload] [macOS] [iOS] [visionOS]
#
# With no platform, builds all three. Writes $RELEASE_DIR/appstore/<platform>/ (RELEASE_DIR defaults
# to .build/release). --upload sends each build to App Store Connect instead of exporting it.
#
# Signing is automatic, with the Apple account signed in to Xcode > Settings > Apple Accounts, so
# this runs on your Mac rather than in CI. The team is --team, else APPLE_TEAM_ID, else the only
# team with a Developer ID Application identity in your keychains.
#
# App Store Connect rejects builds made with a beta Xcode, so this refuses to run with one. To
# choose an Xcode, set DEVELOPER_DIR.
set -euo pipefail
# shellcheck source=Scripts/release/common.sh
. "$(dirname "$0")/common.sh"

usage="usage: Scripts/release/appstore.sh [--team TEAM_ID] [--build-number N] [--upload] [macOS] [iOS] [visionOS]"
team=${APPLE_TEAM_ID:-}
build_number=
destination="export"
platforms=()
while [ $# -gt 0 ]; do
    case $1 in
    --team) team=${2:?$usage}; shift 2 ;;
    --build-number) build_number=${2:?$usage}; shift 2 ;;
    --upload) destination=upload; shift ;;
    macOS | iOS | visionOS) platforms+=("$1"); shift ;;
    *) die "$usage" ;;
    esac
done
[ ${#platforms[@]} -gt 0 ] || platforms=(macOS iOS visionOS)
[ -n "$team" ] || team=$(detect_team)
[[ $team =~ ^[A-Z0-9]{10}$ ]] || die "\"$team\" isn't a team ID (10 letters and digits)."
[ -z "$build_number" ] || [[ $build_number =~ ^[1-9][0-9]*$ ]] ||
    die "--build-number must be a positive integer, not \"$build_number\"."

# A beta's build number ends in a lowercase letter: 27C5035i, where a release is 27A9275.
xcode_build=$(xcodebuild -version | awk '/Build version/ { print $3 }')
[[ ! $xcode_build =~ [a-z]$ ]] ||
    die "Xcode $xcode_build is a beta, which App Store Connect rejects. Set DEVELOPER_DIR to a release, such as /Applications/Xcode.app/Contents/Developer."

# Signs Tablet's own targets, not the packages' resource bundles; see Config/Signing.xcconfig.
settings=(TABLET_CODE_SIGN_STYLE=Automatic "TABLET_CODE_SIGN_IDENTITY=Apple Development"
    "TABLET_DEVELOPMENT_TEAM=$team" TABLET_RELEASE_CHANNEL=app-store)
if [ -n "$build_number" ]; then settings+=("CURRENT_PROJECT_VERSION=$build_number"); fi

for platform in "${platforms[@]}"; do
    directory=$RELEASE_DIR/appstore/$platform
    archive=$directory/Tablet.xcarchive
    rm -rf "$directory"
    mkdir -p "$directory"

    begin_group "Archive for $platform"
    xcodebuild archive \
        -project "$REPO_ROOT/Tablet.xcodeproj" -scheme Tablet -configuration Release \
        -destination "generic/platform=$platform" -archivePath "$archive" \
        -derivedDataPath "$REPO_ROOT/.build/AppStoreDerivedData" -onlyUsePackageVersionsFromResolvedFile \
        -allowProvisioningUpdates -quiet "${settings[@]}"
    end_group

    options=$directory/ExportOptions.plist
    cp "$REPO_ROOT/Config/ExportOptions-AppStore.plist" "$options"
    /usr/libexec/PlistBuddy -c "Set :destination $destination" "$options"
    /usr/libexec/PlistBuddy -c "Add :teamID string $team" "$options"

    begin_group "$([ "$destination" = upload ] && echo Upload || echo Export) for $platform"
    xcodebuild -exportArchive -archivePath "$archive" -exportPath "$directory/export" \
        -exportOptionsPlist "$options" -allowProvisioningUpdates -quiet
    end_group

    if [ "$destination" = upload ]; then
        note "Uploaded the $platform build to App Store Connect."
    else
        note "Exported $(find "$directory/export" \( -name '*.pkg' -o -name '*.ipa' \) | head -1)"
    fi
done
