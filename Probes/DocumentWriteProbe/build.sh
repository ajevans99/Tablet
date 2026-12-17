#!/bin/sh
# Builds the Document API write probe into .build/Probes. Needs Xcode 27 (set DEVELOPER_DIR).
set -eu
cd "$(dirname "$0")/../.."
APP=.build/Probes/DocumentWriteProbe.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Probes/DocumentWriteProbe/Info.plist "$APP/Contents/Info.plist"
xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor -O \
    -target arm64-apple-macos27.0 \
    Probes/DocumentWriteProbe/ProbeApp.swift -o "$APP/Contents/MacOS/DocumentWriteProbe"
codesign --force --sign - "$APP"
echo "$APP"
