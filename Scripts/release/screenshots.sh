#!/bin/bash
# Takes the App Store screenshots of the sample database in a booted simulator.
#
#   Scripts/release/screenshots.sh SIMULATOR APP DIRECTORY
#
# SIMULATOR is a booted device's identifier, and APP a Debug or Release build for it. Reinstalls
# Tablet there, so its saved queries and settings are lost. App Store Connect takes the sizes of
# the iPhone 18 Pro Max (1320 x 2868), the iPad Pro 13-inch (2064 x 2752), and the 4K Apple Vision
# Pro simulator (3840 x 2160).
set -euo pipefail
[ $# -eq 3 ] || { echo "usage: Scripts/release/screenshots.sh SIMULATOR APP DIRECTORY" >&2; exit 1; }
device=$1 app=$2 directory=$3
bundle=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
mkdir -p "$directory"

xcrun simctl uninstall "$device" "$bundle"
xcrun simctl install "$device" "$app"
# Apple Vision Pro has no status bar.
xcrun simctl status_bar "$device" override --time 9:41 --batteryState discharging --batteryLevel 100 \
    --wifiBars 3 --cellularBars 4 2>/dev/null || true

# capture NAME LAUNCH-ARGUMENT...
capture() {
    local name=$1
    shift
    xcrun simctl terminate "$device" "$bundle" 2>/dev/null || true
    xcrun simctl launch "$device" "$bundle" -TabletOpenSample YES "$@" >/dev/null
    sleep 10
    xcrun simctl io "$device" screenshot "$directory/$name.png" 2>/dev/null
    # App Store Connect rejects images with an alpha channel, which JPEG doesn't have.
    sips -s format jpeg -s formatOptions best "$directory/$name.png" --out "$directory/$name.jpg" >/dev/null
    rm "$directory/$name.png"
    echo "$directory/$name.jpg"
}

query="SELECT title, authors.name AS author,
       sum(quantity) AS sold
FROM order_items
JOIN books ON books.id = book_id
JOIN authors ON authors.id = author_id
GROUP BY books.id
ORDER BY sold DESC, title
LIMIT 20"

books="SELECT title, name AS author, price
FROM books
JOIN authors ON authors.id = author_id
WHERE published < 1900
ORDER BY published"

capture 1-data -TabletSelectTable books
capture 2-inspector -TabletSelectTable books -TabletShow inspector -TabletFocus "4 author_id" -InspectorPane selection
capture 3-query -TabletQuery "$query" -TabletQueryName "Best Sellers"
capture 4-describe -TabletQuery "$books" -TabletQueryName "19th-Century Books" \
    -TabletDescribeChange "Only authors from England"
capture 5-diagram -TabletSelectTable books -TabletShow diagram
capture 6-statistics -TabletSelectTable order_items -TabletShow inspector -TabletFocus "3 unit_price" -InspectorPane column
capture 7-structure -TabletSelectTable books -TabletShow structure

xcrun simctl status_bar "$device" clear 2>/dev/null || true
