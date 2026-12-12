#!/bin/sh
# Builds deskdash for iPhone (Phone/, docs/iphone.md): the app and its widgets, with swiftc and Xcode's iOS SDK, no
# Xcode project, as scripts/build-widget.sh does for the Mac.
#
#   scripts/build-phone.sh                 for the iOS Simulator: .build/phone/sim/deskdash.app, signed ad hoc
#   scripts/build-phone.sh --install [ID]  and install it on a simulator (the booted one, or the UDID given) and open it
#   scripts/build-phone.sh --demo [ID]     the same, opened with sample Macs
#   scripts/build-phone.sh --gallery [ID]  the same, showing every widget size with sample Macs (for screenshots)
#
# For a real iPhone it needs what only the owner of the Apple Developer account can set up (docs/iphone.md): the app
# IDs local.deskdash.phone and local.deskdash.phone.widgets with the app group group.local.deskdash.phone, and a
# development provisioning profile for each, with this iPhone in it. Not done here yet.
set -eu
cd "$(dirname "$0")/.."
. scripts/widget-sources.sh

install=false
demo=false
gallery=false
device=booted
for arg in "$@"; do
  case $arg in
    --install) install=true ;;
    --demo) install=true; demo=true ;;
    --gallery) install=true; demo=true; gallery=true ;;
    -h|--help) sed -n '2,/^set -eu/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "build-phone.sh: unknown option '$arg' (try --help)" >&2; exit 2 ;;
    *) device=$arg ;;
  esac
done

sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
target=arm64-apple-ios17.0-simulator
out=.build/phone/sim
app="$out/deskdash.app"
appex="$app/PlugIns/DeskDashPhoneWidgets.appex"
rm -rf "$app"
mkdir -p "$appex"

# The Foundation-only sources the Macs share (RemoteStatus, Meter, Words...), the demo Macs, and the phone's own.
shared="$WIDGET_SHARED Widget/Extension/Demo.swift Phone/Shared/*.swift"
# The simulator takes a program's entitlements (the app group) from a section of the binary, as Xcode puts them there.
entitle="-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __entitlements -Xlinker Phone/deskdash.entitlements"
echo "building the app"
# The app also carries the widgets' views (-D WIDGET_PREVIEW leaves out their @main), for its `-gallery` of every size.
xcrun swiftc -O -parse-as-library -D WIDGET_PREVIEW -target "$target" -sdk "$sdk" -module-name deskdash $entitle \
  Phone/App/*.swift Phone/Widgets/*.swift $shared -o "$app/deskdash"
echo "building the widgets"
xcrun swiftc -O -parse-as-library -application-extension -target "$target" -sdk "$sdk" -module-name DeskDashPhoneWidgets \
  -Xlinker -e -Xlinker _NSExtensionMain $entitle \
  Phone/Widgets/*.swift $shared -o "$appex/DeskDashPhoneWidgets"

cp Phone/App-Info.plist "$app/Info.plist"
# The icon: Widget/Icon/artwork-1024.png (full bleed, as iOS wants), without its alpha, compiled by actool.
icons="$out/Icons.xcassets/AppIcon.appiconset"
rm -rf "$out/Icons.xcassets"
mkdir -p "$icons"
sips -s format jpeg Widget/Icon/artwork-1024.png --out "$out/icon.jpg" >/dev/null
sips -s format png "$out/icon.jpg" --out "$icons/icon-1024.png" >/dev/null
cat > "$icons/Contents.json" <<'JSON'
{ "images": [ { "filename": "icon-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024" } ],
  "info": { "author": "deskdash", "version": 1 } }
JSON
xcrun actool "$out/Icons.xcassets" --compile "$app" --platform iphonesimulator --minimum-deployment-target 17.0 \
  --app-icon AppIcon --output-partial-info-plist "$out/icon.plist" --output-format human-readable-text >/dev/null
/usr/libexec/PlistBuddy -c "Merge $out/icon.plist" "$app/Info.plist" >/dev/null
cp Phone/Widgets-Info.plist "$appex/Info.plist"
copy_words "$app" "$app/Info.plist"
copy_words "$appex" "$appex/Info.plist"
for plist in "$app/Info.plist" "$appex/Info.plist"; do
  plutil -replace CFBundleSupportedPlatforms -json '["iPhoneSimulator"]' "$plist"
  stamp "$plist"
  plutil -lint -s "$plist"
done

codesign --force --sign - --entitlements Phone/deskdash.entitlements "$appex"
codesign --force --sign - --entitlements Phone/deskdash.entitlements "$app"
echo "built $app"

if $install; then
  xcrun simctl install "$device" "$app"
  xcrun simctl terminate "$device" local.deskdash.phone 2>/dev/null || true
  if $gallery; then
    xcrun simctl launch "$device" local.deskdash.phone -demo -gallery
  elif $demo; then
    xcrun simctl launch "$device" local.deskdash.phone -demo
  else
    xcrun simctl launch "$device" local.deskdash.phone
  fi
fi
