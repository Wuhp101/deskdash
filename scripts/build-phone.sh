#!/bin/sh
# Builds deskdash for iPhone (Phone/, docs/iphone.md): the app and its widgets, with swiftc and Xcode's iOS SDK, no
# Xcode project, as scripts/build-widget.sh does for the Mac.
#
#   scripts/build-phone.sh                 for the iOS Simulator: .build/phone/sim/deskdash.app, signed ad hoc
#   scripts/build-phone.sh --preview       isolated simulator build without a codesign step
#   scripts/build-phone.sh --install [ID]  and install it on a simulator (the booted one, or the UDID given) and open it
#   scripts/build-phone.sh --demo [ID]     the same, opened with sample Macs
#   scripts/build-phone.sh --gallery [ID]  the same, showing every widget size with sample Macs (for screenshots)
#   scripts/build-phone.sh --adhoc         for your iPhones, signed for ad hoc distribution: an install page (the .ipa, its
#                                          manifest and index.html) in ADHOC_DIR, to open at ADHOC_URL on the iPhone
#   scripts/build-phone.sh --device [ID]   for an iPhone connected to this Mac, signed for development, and installed
#                                          and opened there (the iPhone given, or the only one connected)
#
# A build for real iPhones signs with your own Apple Developer team and IDs, from Phone/device.env (gitignored):
#
#   TEAM=ABCDE12345                       the team ID
#   BUNDLE_ID=com.example.deskdash        the app's ID; the widgets get BUNDLE_ID.widgets
#   ASC_ENV=~/.appstoreconnect/team.env   the team's App Store Connect API key: ASC_KEY_ID=, ASC_ISSUER_ID=, ASC_KEY_PATH=
#   DEVICES="Name's iPhone"               optional: which registered iPhones (by name) the profiles list; all of them if unset
#   ADHOC_DIR=/path/served/at/ADHOC_URL   for --adhoc: a folder a web server serves over HTTPS
#   ADHOC_URL=https://example.com/deskdash-install
#
# scripts/phone-profiles.py makes the App IDs and the profiles through the API with that key. The app and its widgets
# share their data through a keychain access group (TEAM.BUNDLE_ID.shared), which every profile allows, so no app
# group (which only the developer website can make) is needed. A development build also needs Developer Mode on the
# iPhone; an ad hoc one does not.
set -eu
cd "$(dirname "$0")/.."
. scripts/widget-sources.sh

preview=false
install=false
demo=false
gallery=false
mode=sim
device=
for arg in "$@"; do
  case $arg in
    --preview) preview=true ;;
    --install) install=true ;;
    --demo) install=true; demo=true ;;
    --gallery) install=true; demo=true; gallery=true ;;
    --adhoc) mode=adhoc ;;
    --device) mode=device ;;
    -h|--help) sed -n '2,/^set -eu/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "build-phone.sh: unknown option '$arg' (try --help)" >&2; exit 2 ;;
    *) device=$arg ;;
  esac
done

if $preview && { [ "$mode" != sim ] || $install; }; then
  echo "--preview runs alone" >&2
  exit 2
fi
if [ $mode = sim ]; then
  app_id=local.deskdash.phone
  sdk_name=iphonesimulator
  target=arm64-apple-ios17.0-simulator
  out=.build/phone/sim
  if $preview; then mkdir -p .build; out=$(mktemp -d .build/phone-preview.XXXXXXXX); fi
  platform=iPhoneSimulator
else
  [ -f Phone/device.env ] || { echo "build-phone.sh: --$mode needs Phone/device.env (try --help)" >&2; exit 2; }
  DEVICES=
  . ./Phone/device.env
  app_id=$BUNDLE_ID
  sdk_name=iphoneos
  target=arm64-apple-ios17.0
  out=.build/phone/$mode
  platform=iPhoneOS
fi
widgets_id=$app_id.widgets
sdk=$(xcrun --sdk $sdk_name --show-sdk-path)
app="$out/deskdash.app"
appex="$app/PlugIns/DeskDashPhoneWidgets.appex"
rm -rf "$app"
mkdir -p "$appex"

# The Foundation-only sources the Macs share (RemoteStatus, Meter, Words...), the demo Macs, and the phone's own.
shared="$WIDGET_SHARED Widget/Extension/Demo.swift Widget/Extension/ReportSignal.swift Phone/Shared/*.swift"
# The simulator's app group (Phone/Shared/PhoneData.swift reads its name from the Info.plist). The simulator takes a
# program's entitlements from a section of the binary, as Xcode puts them there.
entitlements="$out/deskdash.entitlements"
entitle=
if [ $mode = sim ]; then
  cat > "$entitlements" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
	<key>com.apple.security.application-groups</key><array><string>group.$app_id</string></array>
</dict></plist>
EOF
  entitle="-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __entitlements -Xlinker $entitlements"
fi
echo "building the app"
# The app also carries the widgets' views (-D WIDGET_PREVIEW leaves out their @main), for its `-gallery` of every size.
xcrun --sdk $sdk_name swiftc -O -parse-as-library -D WIDGET_PREVIEW -target "$target" -sdk "$sdk" -module-name deskdash $entitle \
  Phone/App/*.swift Widget/Host/DeviceReport.swift Phone/Widgets/*.swift $shared -o "$app/deskdash"
echo "building the widgets"
xcrun --sdk $sdk_name swiftc -O -parse-as-library -application-extension -target "$target" -sdk "$sdk" -module-name DeskDashPhoneWidgets \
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
# The asset compiler may retain another Xcode build's working directory.
xcrun actool "$PWD/$out/Icons.xcassets" --compile "$PWD/$app" --platform $sdk_name --minimum-deployment-target 17.0 \
  --target-device iphone --target-device ipad --app-icon AppIcon --output-partial-info-plist "$PWD/$out/icon.plist" \
  --output-format human-readable-text >"$out/actool.log" || { cat "$out/actool.log" >&2; exit 1; }
/usr/libexec/PlistBuddy -c "Merge $out/icon.plist" "$app/Info.plist" >/dev/null
cp Phone/Widgets-Info.plist "$appex/Info.plist"
plutil -replace CFBundleIdentifier -string "$app_id" "$app/Info.plist"
plutil -replace CFBundleIdentifier -string "$widgets_id" "$appex/Info.plist"
copy_words "$app" "$app/Info.plist"
copy_words "$appex" "$appex/Info.plist"
cp Phone/PrivacyInfo.xcprivacy "$app/"
cp Phone/PrivacyInfo.xcprivacy "$appex/"
build_number=$(date +%Y%m%d%H%M)
for plist in "$app/Info.plist" "$appex/Info.plist"; do
  plutil -replace CFBundleSupportedPlatforms -json "[\"$platform\"]" "$plist"
  if [ $mode = sim ]; then
    plutil -replace DeskdashAppGroup -string "group.$app_id" "$plist"
  else
    plutil -remove DeskdashAppGroup "$plist"
    plutil -replace DeskdashKeychainGroup -string "$TEAM.$app_id.shared" "$plist"
    plutil -replace CFBundleVersion -string "$build_number" "$plist"
  fi
  stamp "$plist"
  plutil -lint -s "$plist"
done

if [ $mode = sim ]; then
  if $preview; then echo "built $app"; exit 0; fi
  codesign --force --sign - --entitlements "$entitlements" "$appex"
  codesign --force --sign - --entitlements "$entitlements" "$app"
  echo "built $app"
  if $install; then
    device=${device:-booted}
    xcrun simctl install "$device" "$app"
    xcrun simctl terminate "$device" "$app_id" 2>/dev/null || true
    if $gallery; then
      xcrun simctl launch "$device" "$app_id" -demo -gallery
    elif $demo; then
      xcrun simctl launch "$device" "$app_id" -demo
    else
      xcrun simctl launch "$device" "$app_id"
    fi
  fi
  exit 0
fi

# A real iPhone. The identity: this Mac's certificate of the team, for distribution or development.
if [ $mode = adhoc ]; then kind="Apple Distribution"; else kind="Apple Development"; fi
identity=$(security find-identity -v -p codesigning | grep "\"$kind: .*($TEAM)\"" | head -1 | awk '{print $2}')
[ -n "$identity" ] || { echo "build-phone.sh: no \"$kind\" identity of team $TEAM in this Mac's keychain" >&2; exit 1; }
# The profiles, made or reused through the API.
profiles=$out/profiles
python3 -I scripts/phone-profiles.py --env "$ASC_ENV" --kind $( [ $mode = adhoc ] && echo adhoc || echo development ) \
  --cert-sha1 "$identity" --devices "$DEVICES" --out "$profiles" "$app_id" "$widgets_id"
if [ $mode = adhoc ]; then debug=false; else debug=true; fi
sign() { # BUNDLE ID
  cp "$profiles/$2.mobileprovision" "$1/embedded.mobileprovision"
  # The app's own iCloud folder (docs/iphone.md), when the App ID has an iCloud container: then the Macs find the
  # iPhone's folder by themselves. Without one the app asks for a folder in Files, as before.
  icloud=""
  container=$(security cms -D -i "$1/embedded.mobileprovision" 2>/dev/null |
    plutil -extract 'Entitlements.com\.apple\.developer\.icloud-container-identifiers.0' raw - 2>/dev/null || true)
  case "$container" in
    iCloud.*)
      if $debug; then environment=Development; else environment=Production; fi
      icloud="<key>com.apple.developer.icloud-container-identifiers</key><array><string>$container</string></array>
	<key>com.apple.developer.icloud-services</key><array><string>CloudDocuments</string></array>
	<key>com.apple.developer.ubiquity-container-identifiers</key><array><string>$container</string></array>
	<key>com.apple.developer.icloud-container-environment</key><string>$environment</string>"
      echo "$2: iCloud folder $container" ;;
  esac
  cat > "$out/sign.entitlements" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
	<key>application-identifier</key><string>$TEAM.$2</string>
	<key>com.apple.developer.team-identifier</key><string>$TEAM</string>
	<key>get-task-allow</key><$debug/>
	<key>keychain-access-groups</key><array><string>$TEAM.$app_id.shared</string></array>
	$icloud
</dict></plist>
EOF
  codesign --force --sign "$identity" --entitlements "$out/sign.entitlements" --timestamp=none "$1"
}
sign "$appex" "$widgets_id"
sign "$app" "$app_id"
rm -f "$out/sign.entitlements"
echo "built $app"

if [ $mode = adhoc ]; then
  # The install page: the .ipa, the manifest iOS reads, and a page with the link that opens it.
  page=$out/page
  rm -rf "$page" "$out/Payload"
  mkdir -p "$page" "$out/Payload"
  ditto "$app" "$out/Payload/deskdash.app"
  (cd "$out" && zip -qry page/deskdash.ipa Payload)
  rm -rf "$out/Payload"
  version=$(plutil -extract CFBundleShortVersionString raw "$app/Info.plist")
  sips -Z 180 "$icons/icon-1024.png" --out "$page/icon.png" >/dev/null
  cat > "$page/manifest.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>items</key><array><dict>
	<key>assets</key><array>
		<dict><key>kind</key><string>software-package</string><key>url</key><string>$ADHOC_URL/deskdash.ipa</string></dict>
		<dict><key>kind</key><string>display-image</string><key>url</key><string>$ADHOC_URL/icon.png</string></dict>
	</array>
	<key>metadata</key><dict>
		<key>bundle-identifier</key><string>$app_id</string>
		<key>bundle-version</key><string>$version</string>
		<key>kind</key><string>software</string>
		<key>title</key><string>deskdash</string>
	</dict>
</dict></array></dict></plist>
EOF
  # The manifest's address as it is, as Apple writes it: iOS may ignore the link when it is percent-encoded.
  manifest=$ADHOC_URL/manifest.plist
  cat > "$page/index.html" <<EOF
<!DOCTYPE html>
<html lang="zh-Hant"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex"><title>deskdash</title>
<style>body{font:17px -apple-system,sans-serif;background:#000;color:#eee;text-align:center;padding:48px 24px}
img{width:120px;border-radius:27px}a.b{display:inline-block;margin:28px 0 18px;padding:14px 34px;border-radius:14px;
background:#30d158;color:#000;font-weight:700;text-decoration:none}p{color:#9a9a9a;line-height:1.5;max-width:420px;margin:8px auto}</style>
</head><body><img src="icon.png" alt=""><h1>deskdash</h1>
<p>$version ($build_number)</p>
<a class="b" href="itms-services://?action=download-manifest&amp;url=$manifest">安裝 · Install</a>
<p>在 iPhone 的 Safari 打開這頁再點。裝好後到主畫面找 deskdash。<br>Open this page in Safari on the iPhone, then tap.</p>
</body></html>
EOF
  mkdir -p "$ADHOC_DIR"
  cp "$page/deskdash.ipa" "$page/manifest.plist" "$page/index.html" "$page/icon.png" "$ADHOC_DIR/"
  echo "install page: $ADHOC_URL/"
  exit 0
fi

# Development: the iPhone named, or the only one connected.
if [ -z "$device" ]; then
  xcrun devicectl list devices --json-output "$out/devices.json" >/dev/null 2>&1 || true
  device=$(python3 -I -c 'import json, sys
devices = json.load(open(sys.argv[1]))["result"]["devices"]
phones = [d["hardwareProperties"]["udid"] for d in devices
          if d.get("hardwareProperties", {}).get("platform") == "iOS"
          and d.get("hardwareProperties", {}).get("reality") == "physical"
          and d.get("connectionProperties", {}).get("tunnelState") != "unavailable"]
print(phones[0] if len(phones) == 1 else "")' "$out/devices.json" 2>/dev/null || true)
  rm -f "$out/devices.json"
fi
if [ -z "$device" ]; then
  echo "no iPhone to install on: connect it (or give its UDID) and run this again"
  exit 0
fi
xcrun devicectl device install app --device "$device" "$app"
xcrun devicectl device process launch --device "$device" --terminate-existing "$app_id" || true
