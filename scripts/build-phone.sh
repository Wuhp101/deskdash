#!/bin/sh
# Builds deskdash for iPhone (Phone/, docs/iphone.md): the app and its widgets, with swiftc and Xcode's iOS SDK, no
# Xcode project, as scripts/build-widget.sh does for the Mac.
#
#   scripts/build-phone.sh                 for the iOS Simulator: .build/phone/sim/deskdash.app, signed ad hoc
#   scripts/build-phone.sh --install [ID]  and install it on a simulator (the booted one, or the UDID given) and open it
#   scripts/build-phone.sh --demo [ID]     the same, opened with sample Macs
#   scripts/build-phone.sh --gallery [ID]  the same, showing every widget size with sample Macs (for screenshots)
#   scripts/build-phone.sh --device [ID]   for a real iPhone: .build/phone/device/deskdash.app, signed for development,
#                                          and installed and opened on the iPhone given (or the only one connected)
#
# A device build signs with your own Apple Developer team and IDs, from Phone/device.env (gitignored):
#
#   TEAM=ABCDE12345                  the team ID
#   BUNDLE_ID=com.example.deskdash   the app's ID; the widgets get BUNDLE_ID.widgets, the app group group.BUNDLE_ID
#
# Xcode, signed in to that team's account (Xcode › Settings › Accounts), makes the App IDs, the app group and the
# development profiles itself: the script builds a stub project with those IDs under .build/phone/provision with
# -allowProvisioningUpdates, then signs the real build with the profiles Xcode made. The iPhone must be registered with
# the team (connected once to Xcode) and have Developer Mode on.
set -eu
cd "$(dirname "$0")/.."
. scripts/widget-sources.sh

install=false
demo=false
gallery=false
real=false
device=
for arg in "$@"; do
  case $arg in
    --install) install=true ;;
    --demo) install=true; demo=true ;;
    --gallery) install=true; demo=true; gallery=true ;;
    --device) real=true ;;
    -h|--help) sed -n '2,/^set -eu/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "build-phone.sh: unknown option '$arg' (try --help)" >&2; exit 2 ;;
    *) device=$arg ;;
  esac
done

if $real; then
  [ -f Phone/device.env ] || { echo "build-phone.sh: --device needs Phone/device.env with TEAM= and BUNDLE_ID= (try --help)" >&2; exit 2; }
  . ./Phone/device.env
  app_id=$BUNDLE_ID
  sdk_name=iphoneos
  target=arm64-apple-ios17.0
  out=.build/phone/device
  platform=iPhoneOS
else
  app_id=local.deskdash.phone
  sdk_name=iphonesimulator
  target=arm64-apple-ios17.0-simulator
  out=.build/phone/sim
  platform=iPhoneSimulator
fi
widgets_id=$app_id.widgets
group=group.$app_id
sdk=$(xcrun --sdk $sdk_name --show-sdk-path)
app="$out/deskdash.app"
appex="$app/PlugIns/DeskDashPhoneWidgets.appex"
rm -rf "$app"
mkdir -p "$appex"

# The app group both share (Phone/Shared/PhoneData.swift reads its name from the Info.plist).
entitlements="$out/deskdash.entitlements"
cat > "$entitlements" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
	<key>com.apple.security.application-groups</key><array><string>$group</string></array>
</dict></plist>
EOF

# For a device, Xcode makes the App IDs, the group and the profiles, through a stub project with the same IDs: two app
# targets, one per ID, of which only the signing matters.
profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
provision_project() {
  p=.build/phone/provision
  rm -rf "$p"
  mkdir -p "$p/Provision.xcodeproj"
  cp "$entitlements" "$p/Stub.entitlements"
  cat > "$p/Stub.swift" <<'EOF'
import SwiftUI
@main struct Stub: App { var body: some Scene { WindowGroup { Text("deskdash") } } }
EOF
  target_objects() { # DIGIT BUNDLE_ID NAME
    cat <<EOF
		B0000000000000000000000$1 /* $3.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = $3.app; sourceTree = BUILT_PRODUCTS_DIR; };
		C0000000000000000000000$1 /* Stub.swift */ = {isa = PBXBuildFile; fileRef = A00000000000000000000001; };
		D0000000000000000000000$1 /* Sources */ = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (C0000000000000000000000$1); runOnlyForDeploymentPostprocessing = 0; };
		E0000000000000000000000$1 /* $3 */ = {isa = PBXNativeTarget; buildConfigurationList = F0000000000000000000000$1; buildPhases = (D0000000000000000000000$1); buildRules = (); dependencies = (); name = $3; productName = $3; productReference = B0000000000000000000000$1; productType = "com.apple.product-type.application"; };
		F0000000000000000000000$1 = {isa = XCConfigurationList; buildConfigurations = (F1000000000000000000000$1); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; };
		F1000000000000000000000$1 /* Debug */ = {isa = XCBuildConfiguration; buildSettings = {
			CODE_SIGN_ENTITLEMENTS = Stub.entitlements; CODE_SIGN_STYLE = Automatic; DEVELOPMENT_TEAM = $TEAM;
			GENERATE_INFOPLIST_FILE = YES; INFOPLIST_KEY_UILaunchScreen_Generation = YES; CURRENT_PROJECT_VERSION = 1; MARKETING_VERSION = 0.1.0;
			PRODUCT_BUNDLE_IDENTIFIER = "$2"; PRODUCT_NAME = "\$(TARGET_NAME)"; SWIFT_VERSION = 5.0; TARGETED_DEVICE_FAMILY = 1;
		}; name = Debug; };
EOF
  }
  {
    cat <<EOF
// !\$*UTF8*\$!
{ archiveVersion = 1; classes = {}; objectVersion = 56; objects = {
		A00000000000000000000001 /* Stub.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Stub.swift; sourceTree = "<group>"; };
		A00000000000000000000002 /* Stub.entitlements */ = {isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = Stub.entitlements; sourceTree = "<group>"; };
		A00000000000000000000003 = {isa = PBXGroup; children = (A00000000000000000000001, A00000000000000000000002, A00000000000000000000004); sourceTree = "<group>"; };
		A00000000000000000000004 /* Products */ = {isa = PBXGroup; children = (B00000000000000000000001, B00000000000000000000002); name = Products; sourceTree = "<group>"; };
		A00000000000000000000005 /* Project object */ = {isa = PBXProject; buildConfigurationList = A00000000000000000000006; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base); mainGroup = A00000000000000000000003; productRefGroup = A00000000000000000000004; projectDirPath = ""; projectRoot = ""; targets = (E00000000000000000000001, E00000000000000000000002); };
		A00000000000000000000006 = {isa = XCConfigurationList; buildConfigurations = (A00000000000000000000007); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; };
		A00000000000000000000007 /* Debug */ = {isa = XCBuildConfiguration; buildSettings = { SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 17.0; }; name = Debug; };
EOF
    target_objects 1 "$app_id" DeskdashApp
    target_objects 2 "$widgets_id" DeskdashWidgets
    echo '	}; rootObject = A00000000000000000000005; }'
  } > "$p/Provision.xcodeproj/project.pbxproj"
  echo "asking Xcode for the App IDs, the app group and the profiles (team $TEAM)"
  xcodebuild -quiet -project "$p/Provision.xcodeproj" -target DeskdashApp -target DeskdashWidgets -configuration Debug \
    -sdk iphoneos -allowProvisioningUpdates -allowProvisioningDeviceRegistration SYMROOT="$PWD/$p/build" build
}
# profile_for ID: the newest development profile Xcode keeps for that ID, or nothing.
profile_for() {
  best=
  best_date=0
  for f in "$profiles"/*.mobileprovision "$profiles"/*.provisionprofile; do
    [ -f "$f" ] || continue
    security cms -D -i "$f" > "$out/profile.plist" 2>/dev/null || continue
    [ "$(plutil -extract Entitlements.application-identifier raw "$out/profile.plist" 2>/dev/null)" = "$TEAM.$1" ] || continue
    [ "$(plutil -extract Entitlements.get-task-allow raw "$out/profile.plist" 2>/dev/null)" = true ] || continue
    d=$(date -j -u -f %Y-%m-%dT%H:%M:%SZ "$(plutil -extract CreationDate raw "$out/profile.plist")" +%s)
    if [ "$d" -gt "$best_date" ]; then best=$f; best_date=$d; fi
  done
  rm -f "$out/profile.plist"
  echo "$best"
}

# The Foundation-only sources the Macs share (RemoteStatus, Meter, Words...), the demo Macs, and the phone's own.
shared="$WIDGET_SHARED Widget/Extension/Demo.swift Phone/Shared/*.swift"
# The simulator takes a program's entitlements (the app group) from a section of the binary, as Xcode puts them there.
entitle=
$real || entitle="-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __entitlements -Xlinker $entitlements"
echo "building the app"
# The app also carries the widgets' views (-D WIDGET_PREVIEW leaves out their @main), for its `-gallery` of every size.
xcrun --sdk $sdk_name swiftc -O -parse-as-library -D WIDGET_PREVIEW -target "$target" -sdk "$sdk" -module-name deskdash $entitle \
  Phone/App/*.swift Phone/Widgets/*.swift $shared -o "$app/deskdash"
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
xcrun actool "$out/Icons.xcassets" --compile "$app" --platform $sdk_name --minimum-deployment-target 17.0 \
  --app-icon AppIcon --output-partial-info-plist "$out/icon.plist" --output-format human-readable-text >/dev/null
/usr/libexec/PlistBuddy -c "Merge $out/icon.plist" "$app/Info.plist" >/dev/null
cp Phone/Widgets-Info.plist "$appex/Info.plist"
plutil -replace CFBundleIdentifier -string "$app_id" "$app/Info.plist"
plutil -replace CFBundleIdentifier -string "$widgets_id" "$appex/Info.plist"
copy_words "$app" "$app/Info.plist"
copy_words "$appex" "$appex/Info.plist"
for plist in "$app/Info.plist" "$appex/Info.plist"; do
  plutil -replace CFBundleSupportedPlatforms -json "[\"$platform\"]" "$plist"
  plutil -replace DeskdashAppGroup -string "$group" "$plist"
  stamp "$plist"
  plutil -lint -s "$plist"
done

if ! $real; then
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

# A device. The profiles: made by Xcode when there are none yet.
app_profile=$(profile_for "$app_id")
widgets_profile=$(profile_for "$widgets_id")
if [ -z "$app_profile" ] || [ -z "$widgets_profile" ]; then
  provision_project
  app_profile=$(profile_for "$app_id")
  widgets_profile=$(profile_for "$widgets_id")
fi
if [ -z "$app_profile" ] || [ -z "$widgets_profile" ]; then
  echo "build-phone.sh: Xcode made no development profile for $app_id and $widgets_id (is Xcode signed in to team $TEAM?)" >&2
  exit 1
fi
# The identity: the profile's development certificate that this Mac's keychain holds.
security cms -D -i "$app_profile" > "$out/profile.plist"
identity=
i=0
while plutil -extract DeveloperCertificates.$i raw "$out/profile.plist" > "$out/cert.b64" 2>/dev/null; do
  sha=$(base64 -D -i "$out/cert.b64" | shasum -a 1 | cut -d' ' -f1 | tr a-f A-F)
  if security find-identity -v -p codesigning | grep -q "$sha"; then identity=$sha; break; fi
  i=$((i + 1))
done
rm -f "$out/cert.b64" "$out/profile.plist"
[ -n "$identity" ] || { echo "build-phone.sh: no certificate of $app_profile is in this Mac's keychain" >&2; exit 1; }
sign() { # BUNDLE PROFILE ID
  cp "$2" "$1/embedded.mobileprovision"
  cat > "$out/sign.entitlements" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
	<key>application-identifier</key><string>$TEAM.$3</string>
	<key>com.apple.developer.team-identifier</key><string>$TEAM</string>
	<key>get-task-allow</key><true/>
	<key>com.apple.security.application-groups</key><array><string>$group</string></array>
</dict></plist>
EOF
  codesign --force --sign "$identity" --entitlements "$out/sign.entitlements" --timestamp=none "$1"
}
sign "$appex" "$widgets_profile" "$widgets_id"
sign "$app" "$app_profile" "$app_id"
rm -f "$out/sign.entitlements"
echo "built $app"

# The iPhone: the one named, or the only one connected.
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
