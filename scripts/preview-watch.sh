#!/bin/sh
# Standalone sample for a watchOS simulator. No pairing, signing identity or device data.
set -eu
cd "$(dirname "$0")/.."
. scripts/widget-sources.sh
app=".build/watch-preview/Overview.app"
mkdir -p "$app"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Overview</string>
<key>CFBundleIdentifier</key><string>example.deskdash.watchpreview</string>
<key>CFBundleName</key><string>Overview</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>10.0</string>
<key>UIDeviceFamily</key><array><integer>4</integer></array>
<key>WKApplication</key><true/>
<key>WKWatchOnly</key><true/>
</dict></plist>
PLIST
copy_words "$app" "$app/Info.plist"
xcrun --sdk watchsimulator swiftc -parse-as-library -D WATCH_DEMO -target "$(uname -m)-apple-watchos10.0-simulator" \
    -sdk "$(xcrun --sdk watchsimulator --show-sdk-path)" $WIDGET_SHARED Watch/WatchOverview.swift -o "$app/Overview"
echo "$app"
