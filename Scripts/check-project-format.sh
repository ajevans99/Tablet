#!/bin/sh
# Fails if Tablet.xcodeproj/project.xcproj isn't in the canonical form `xcprojformatter` writes.
# xcprojformatter ships with Xcode 27.3 and later; point DEVELOPER_DIR at one, for example:
#   DEVELOPER_DIR=/Applications/Xcode-27.3.0-Beta.2.app/Contents/Developer Scripts/check-project-format.sh
# Fix with: xcrun xcprojformatter --update Tablet.xcodeproj
set -eu
cd "$(dirname "$0")/.."

if ! xcrun --find xcprojformatter >/dev/null 2>&1; then
    echo "xcprojformatter not found in $(xcode-select -p 2>/dev/null || echo 'the active Xcode')." >&2
    echo "It ships with Xcode 27.3+; set DEVELOPER_DIR to one." >&2
    exit 2
fi

if xcrun xcprojformatter Tablet.xcodeproj | diff -u Tablet.xcodeproj/project.xcproj - ; then
    echo "project.xcproj is canonical."
else
    echo "project.xcproj isn't canonical. Run: xcrun xcprojformatter --update Tablet.xcodeproj" >&2
    exit 1
fi
