#!/bin/sh
# Builds deskdash's desktop widgets (Widget/) and installs them as ~/Applications/deskdash Widgets.app: a small app
# that carries the WidgetKit extension. Then right-click the desktop → Edit Widgets and search for "deskdash".
#
# Needs Xcode's macOS SDK (WidgetKit), but no Xcode project: swiftc builds both parts. macOS only loads a widget signed
# by a developer team, so it signs with $DESKDASH_WIDGET_SIGN_IDENTITY, or else the first "Apple Development" identity
# in the keychain. Ad hoc signing builds, but the widget will not show up in the gallery.
set -eu
cd "$(dirname "$0")/.."

out=.build/widget
app="$out/deskdash Widgets.app"
appex="$app/Contents/PlugIns/DeskDashWidgets.appex"
target="$(uname -m)-apple-macos14.0"
sdk=$(xcrun --sdk macosx --show-sdk-path)

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$appex/Contents/MacOS"

xcrun swiftc -O -parse-as-library -target "$target" -sdk "$sdk" \
  Widget/Host/*.swift -o "$app/Contents/MacOS/deskdash-widgets"
# The extension starts at NSExtensionMain, as Xcode links one; started at the WidgetBundle's own main it traps.
xcrun swiftc -O -parse-as-library -application-extension -target "$target" -sdk "$sdk" \
  -Xlinker -e -Xlinker _NSExtensionMain \
  Widget/Extension/*.swift -o "$appex/Contents/MacOS/DeskDashWidgets"

cp Widget/Host-Info.plist "$app/Contents/Info.plist"
cp Widget/Extension-Info.plist "$appex/Contents/Info.plist"

identity=${DESKDASH_WIDGET_SIGN_IDENTITY:-}
if [ -z "$identity" ]; then
  identity=$(security find-identity -v -p codesigning | awk '/"Apple Development/ { print $2; exit }')
fi
if [ -z "$identity" ]; then
  echo "warning: no Apple Development identity; signing ad hoc, and macOS will not list the widget" >&2
  identity=-
fi
codesign --force --sign "$identity" --entitlements Widget/Extension.entitlements "$appex"
codesign --force --sign "$identity" "$app"

dest="$HOME/Applications/deskdash Widgets.app"
mkdir -p "$HOME/Applications"
rm -rf "$dest"
ditto "$app" "$dest"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$dest"
pluginkit -a "$dest/Contents/PlugIns/DeskDashWidgets.appex" 2>/dev/null || true
echo "installed $dest"
