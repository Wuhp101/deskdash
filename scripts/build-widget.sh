#!/bin/sh
# Builds deskdash's desktop widgets (Widget/) for a Mac without the dock screen, such as a laptop, and installs them:
#
#   ~/Applications/deskdash Widgets.app        the widget extension, the page settings window, and deskdash itself as
#                                               a helper app inside it (Contents/Helpers/deskdash Feeder.app): kept
#                                               apart so macOS does not take the running feeder for the app, which
#                                               would then not open its window
#   LaunchAgent local.deskdash.widgets          runs `deskdash widgets` at login: it gathers what the dashboard would
#                                               show and writes it for the widgets, and does nothing else (no window,
#                                               menu bar icon or sounds, and it leaves the displays alone)
#   ~/.config/deskdash/config.json              its settings (weather place, tickers, photos), made once from
#                                               config.example.json's defaults; edit it by hand
#
# Everything runs from the home folder, so the widgets keep working even when this checkout's volume is not mounted.
# Then right-click the desktop → Edit Widgets and search for "deskdash".
#
#   scripts/build-widget.sh            build, install, and (re)start the feeder
#   scripts/build-widget.sh --remove   stop the feeder and take the app out (the widget data stays)
#
# Needs Xcode's macOS SDK (WidgetKit), but no Xcode project: swiftc builds the widget. macOS only loads a widget signed
# by a developer team, so it signs with $DESKDASH_WIDGET_SIGN_IDENTITY, or else the first "Apple Development" identity
# in the keychain. Ad hoc signing builds, but the widget will not show up in the gallery.
set -eu
cd "$(dirname "$0")/.."
. scripts/widget-sources.sh

label=local.deskdash.widgets
plist=$HOME/Library/LaunchAgents/$label.plist
domain=gui/$(id -u)
dest="$HOME/Applications/deskdash Widgets.app"
confdir=$HOME/.config/deskdash
logfile=$HOME/Library/Logs/deskdash-widgets.log

unload() {
  launchctl bootout "$domain/$label" 2>/dev/null || return 0
  for _ in 1 2 3 4 5 6 7 8 9 10; do  # bootout returns before the job is gone
    launchctl print "$domain/$label" >/dev/null 2>&1 || return 0
    sleep 0.5
  done
}

if [ "${1:-}" = --remove ]; then
  unload
  rm -f "$plist"
  rm -rf "$dest"
  echo "Removed $label and $dest."
  exit 0
fi

out=.build/widget
app="$out/deskdash Widgets.app"
appex="$app/Contents/PlugIns/DeskDashWidgets.appex"
target="$(uname -m)-apple-macos14.0"
sdk=$(xcrun --sdk macosx --show-sdk-path)

swift build -c release
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$appex/Contents/MacOS"

# The app draws the widgets too (its settings show pictures of them): the extension's views go in, without their @main.
xcrun swiftc -O -parse-as-library -D WIDGET_PREVIEW -target "$target" -sdk "$sdk" \
  Widget/Host/*.swift Widget/Extension/*.swift $WIDGET_SHARED -o "$app/Contents/MacOS/deskdash-widgets"
# The extension starts at NSExtensionMain, as Xcode links one; started at the WidgetBundle's own main it traps.
# Its App Intent (TurnPage: clicking turns the rotating widget's pages) needs the metadata Xcode would make: the
# compiler's constant values, then appintentsmetadataprocessor, which writes Metadata.appintents into Resources.
intents=$out/intents
rm -rf "$intents"
mkdir -p "$intents" "$appex/Contents/Resources"
printf '%s' '["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutsProvider","DynamicOptionsProvider"]' \
  > "$intents/protocols.json"
for f in Widget/Extension/*.swift $WIDGET_SHARED; do echo "$PWD/$f"; done > "$intents/sources.txt"
echo "$PWD/$intents/DeskDashWidgets.swiftconstvalues" > "$intents/consts.txt"
xcrun swiftc -O -wmo -parse-as-library -application-extension -target "$target" -sdk "$sdk" -module-name DeskDashWidgets \
  -Xlinker -e -Xlinker _NSExtensionMain \
  -emit-const-values-path "$intents/DeskDashWidgets.swiftconstvalues" \
  -Xfrontend -const-gather-protocols-file -Xfrontend "$intents/protocols.json" \
  Widget/Extension/*.swift $WIDGET_SHARED -o "$appex/Contents/MacOS/DeskDashWidgets"
xcrun appintentsmetadataprocessor --output "$appex/Contents/Resources" \
  --toolchain-dir "$(dirname "$(dirname "$(dirname "$(xcrun --find swiftc)")")")" --module-name DeskDashWidgets \
  --sdk-root "$sdk" --xcode-version "$(xcodebuild -version | awk '/Build version/ { print $3 }')" \
  --platform-family macOS --deployment-target 14.0 --target-triple "$target" \
  --source-file-list "$intents/sources.txt" --swift-const-vals-list "$intents/consts.txt" \
  --binary-file "$appex/Contents/MacOS/DeskDashWidgets" --quiet-warnings 2>&1 | grep -v "^20.*appintentsmetadataprocessor" || true
[ -d "$appex/Contents/Resources/Metadata.appintents" ] || { echo "no App Intents metadata: clicks will not turn pages" >&2; }
feeder="$app/Contents/Helpers/deskdash Feeder.app"
mkdir -p "$feeder/Contents/MacOS"
cp .build/release/deskdash "$feeder/Contents/MacOS/deskdash"
# deskdash's own Info.plist (its Photos and Local Network reasons) under the helper's name, never in the Dock.
cp Support/Info.plist "$feeder/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.deskdash.widgets.feeder "$feeder/Contents/Info.plist"
plutil -replace CFBundleName -string "DeskDash Feeder" "$feeder/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string "DeskDash Feeder" "$feeder/Contents/Info.plist"
mkdir -p "$feeder/Contents/Resources"
cp Widget/Icon/AppIcon.icns "$feeder/Contents/Resources/"
plutil -replace LSBackgroundOnly -bool true "$feeder/Contents/Info.plist"

cp Widget/Host-Info.plist "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Resources"
cp Widget/Icon/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"  # made from Widget/Icon/artwork-1024.png
# The welcome's picture, and the two scripts it puts in ~/.local/state/deskdash/hooks for Claude's plan limits.
cp Widget/Host/Resources/*.png "$app/Contents/Resources/"
mkdir -p "$app/Contents/Resources/hooks"
cp hooks/claude-statusline.sh hooks/claude-usage.sh "$app/Contents/Resources/hooks/"
cp Widget/Extension-Info.plist "$appex/Contents/Info.plist"
# The words, in both: the app's and the widgets' (each loads its language's table itself), and the App Intents' (the
# widget's Edit sheet, which macOS words in its own language). The feeder reads the app's (Sources/deskdash/Words.swift).
copy_words "$app/Contents/Resources" "$app/Contents/Info.plist"
copy_words "$appex/Contents/Resources" "$appex/Contents/Info.plist"
# A new build number every build: macOS caches the widget list per version, and keeps offering the old widgets otherwise.
build=$(date +%Y%m%d%H%M%S)
plutil -replace CFBundleVersion -string "$build" "$app/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$build" "$appex/Contents/Info.plist"
stamp_mac "$app/Contents/Info.plist"
stamp_mac "$feeder/Contents/Info.plist"
stamp_mac "$appex/Contents/Info.plist"  # the Macs page compares the other Macs' builds with this one

identity=${DESKDASH_WIDGET_SIGN_IDENTITY:-}
if [ -z "$identity" ]; then
  identity=$(security find-identity -v -p codesigning | awk '/"Apple Development/ { print $2; exit }')
fi
if [ -z "$identity" ]; then
  echo "warning: no Apple Development identity; signing ad hoc, and macOS will not list the widget" >&2
  identity=-
fi
codesign --force --sign "$identity" --entitlements Widget/Extension.entitlements "$appex"
codesign --force --sign "$identity" "$feeder"
codesign --force --sign "$identity" "$app"

unload
# A widget process still running the previous build has the old build number, and macOS then refuses what it draws
# ("Bundle version did not match") and puts the next try an hour off. End it before the new bundle goes in, not after:
# ended after, it had already asked for reloads during the copy. The same for the app: one left open is the previous
# build whatever is on disk, and it asks the widgets to reload too. It is opened again at the end, the new one.
app_was_open=
pgrep -x deskdash-widgets >/dev/null 2>&1 && app_was_open=1
pkill -x deskdash-widgets 2>/dev/null || true
pkill -x DeskDashWidgets 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$dest"
ditto "$app" "$dest"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$dest"
pluginkit -a "$dest/Contents/PlugIns/DeskDashWidgets.appex" 2>/dev/null || true
# Once more, now that the extension is known: the App Intents index can read the app before it, finds no intents, and
# macOS then draws nothing for the widgets with settings (the rotating, board and market ones).
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f -R "$dest"
pkill -x DeskDashWidgets 2>/dev/null || true  # one macOS started from the old bundle during the copy

# The feeder's own settings, apart from the dock screen's config.json: this Mac is another place.
mkdir -p "$confdir" "$(dirname "$plist")" "$(dirname "$logfile")"
[ -f "$confdir/config.json" ] || printf '// deskdash widgets on this Mac. Every key is optional: see config.example.json.\n{}\n' > "$confdir/config.json"

xml() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key><array>
    <string>$(xml "$dest/Contents/Helpers/deskdash Feeder.app/Contents/MacOS/deskdash")</string><string>widgets</string>
    <string>--config</string><string>$(xml "$confdir/config.json")</string>
  </array>
  <key>WorkingDirectory</key><string>$(xml "$confdir")</string>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>ProcessType</key><string>Background</string>
  <key>LowPriorityIO</key><true/>
  <key>StandardOutPath</key><string>$(xml "$logfile")</string>
  <key>StandardErrorPath</key><string>$(xml "$logfile")</string>
</dict>
</plist>
EOF
plutil -lint -s "$plist"
launchctl bootstrap "$domain" "$plist"
"$dest/Contents/MacOS/deskdash-widgets" reload 2>/dev/null || true  # redraw every widget now, with the new build
[ -z "$app_was_open" ] || open "$dest"
echo "installed $dest; $label feeds the widgets (settings: $confdir/config.json, log: $logfile)"
