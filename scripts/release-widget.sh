#!/bin/sh
# Builds deskdash Widgets for download: one app for Apple silicon and Intel Macs, signed with a Developer ID,
# notarized by Apple and stapled, zipped for a GitHub release. Nothing is installed on this Mac.
#
#   scripts/release-widget.sh              the release: dist/deskdash-Widgets-<version>.zip and its .sha256
#   scripts/release-widget.sh --check      only check that this Mac can sign and notarize; builds nothing
#   scripts/release-widget.sh --preview-fleet   isolated ad hoc build with embedded updaters, never published
#   scripts/release-widget.sh --unsigned   build and assemble only, signed ad hoc (or with
#                                          $DESKDASH_WIDGET_SIGN_IDENTITY): to look at the bundle, never to hand out
#
# What it makes (dist/deskdash Widgets.app):
#   Contents/MacOS/deskdash-widgets                                 the settings app (Widget/Host)
#   Contents/PlugIns/DeskDashWidgets.appex                          the widgets (Widget/Extension), sandboxed
#   Contents/Helpers/deskdash Feeder.app                            `deskdash widgets`, which gathers their data
#   Contents/Library/LaunchAgents/local.deskdash.widgets.agent.plist  the feeder at login, registered by the app on
#                                                                   its first run (SMAppService), not by a script
#   Contents/Resources/LICENSE, THIRD-PARTY-NOTICES.md              the licenses, also beside the app in the zip
# The version and build number come from VERSION. Every binary is arm64 + x86_64, built for macOS 14 or later, with
# the hardened runtime, and the entitlements in Widget/*.entitlements.
#
# Needs Xcode (its macOS SDK, notarytool, stapler) and, for a release, two things only the owner of the Apple
# Developer account can set up once (docs/releasing.md):
#   - a "Developer ID Application" identity in the login keychain ($DESKDASH_SIGN_IDENTITY names one, if several)
#   - a notarytool keychain profile, "deskdash-notary" unless $DESKDASH_NOTARY_PROFILE names another
# Without them it stops before building, and says which is missing and how to set it up.
set -eu
cd "$(dirname "$0")/.."
. scripts/widget-sources.sh

fleet=false
preview_fleet=false
unsigned=false
check_only=false
for arg in "$@"; do
  case $arg in
    --fleet) fleet=true ;;  # owner only, through Publish Updates.command
    --preview-fleet) [ "$#" = 1 ] || exit 2; fleet=true; unsigned=true; preview_fleet=true ;;
    --unsigned) unsigned=true ;;
    --check) check_only=true ;;
    -h|--help) sed -n '2,/^set -eu/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "release-widget.sh: unknown argument '$arg' (try --help)" >&2; exit 2 ;;
  esac
done

field() { sed -n "s/^$1=//p" VERSION | tr -d ' \r'; }
version=$(field version)
build=$(field build)
case $version in ''|*[!0-9.]*) echo "VERSION: version= must be like 1.2.3, not '$version'" >&2; exit 1 ;; esac
case $build in ''|*[!0-9]*) echo "VERSION: build= must be a whole number, not '$build'" >&2; exit 1 ;; esac

if $preview_fleet; then
  . scripts/fleet.sh
  DESKDASH_PHONE_BUNDLE_ID=com.example.deskdash
  pin_fleet_phone
  mkdir -p .build
  release_root=$(mktemp -d .build/fleet-preview.XXXXXXXX)
  build=$(date +%Y%m%d%H%M%S)
elif $fleet; then
  if $unsigned || $check_only; then exit 2; fi
  . scripts/fleet.sh
  prepare_fleet
fi

profile=${DESKDASH_NOTARY_PROFILE:-deskdash-notary}
identity=
if ! $unsigned; then
  # Check both before an eight-minute build, and name everything that is missing at once.
  missing=
  ids=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p')
  if [ -n "${DESKDASH_SIGN_IDENTITY:-}" ]; then
    identity=$DESKDASH_SIGN_IDENTITY
    printf '%s\n' "$ids" | grep -qxF "$identity" || missing="$missing
  - The identity \"$identity\" (DESKDASH_SIGN_IDENTITY) is not a valid Developer ID Application identity in the
    keychain. \`security find-identity -v -p codesigning\` lists those that are."
  else
    count=$(printf '%s' "$ids" | grep -c . || true)
    if [ "$count" -eq 1 ]; then
      identity=$ids
    elif [ "$count" -eq 0 ]; then
      missing="$missing
  - No \"Developer ID Application\" signing identity in the keychain (\"Apple Development\" and \"Apple
    Distribution\" do not count: macOS only opens a downloaded app signed with a Developer ID). The Account Holder
    of the Apple Developer team makes one: Xcode → Settings → Accounts → the team → Manage Certificates → + →
    Developer ID Application. It lands in the login keychain with its private key."
    else
      missing="$missing
  - Several Developer ID Application identities; name the one to use:
$(printf '%s\n' "$ids" | sed 's/^/      /')
    DESKDASH_SIGN_IDENTITY=\"Developer ID Application: ...\" scripts/release-widget.sh"
    fi
  fi
  # notarytool reads the profile from the keychain before it goes online: a missing one fails at once.
  if ! check=$(xcrun notarytool history --keychain-profile "$profile" 2>&1); then
    case $check in
      *"No Keychain password item found"*|*"keychain"*|*"Keychain"*)
        missing="$missing
  - No notarytool keychain profile named \"$profile\". Store one once (an app-specific password from
    account.apple.com → Sign-In and Security → App-Specific Passwords; the Team ID is the 10 characters in the
    identity's name):
      xcrun notarytool store-credentials \"$profile\" --apple-id YOUR_APPLE_ID --team-id TEAMID
    It asks for the password and keeps it in the login keychain. DESKDASH_NOTARY_PROFILE names another profile." ;;
      *)
        missing="$missing
  - The notarytool profile \"$profile\" could not be checked:
$(printf '%s\n' "$check" | sed 's/^/      /' | head -5)" ;;
    esac
  fi
  if [ -n "$missing" ]; then
    echo "release-widget.sh: not signing deskdash Widgets $version ($build): this Mac is missing$missing

Nothing was built. docs/releasing.md has the one-time setup. To check the build and the bundle without them:
  scripts/release-widget.sh --unsigned" >&2
    exit 1
  fi
  echo "signing as \"$identity\", notarizing with the profile \"$profile\""
  if $check_only; then echo "ready to release deskdash Widgets $version ($build)"; exit 0; fi
fi

scripts/check-widget-drawing.sh  # a page that cannot be drawn is a blank widget on every Mac this reaches

sdk=$(xcrun --sdk macosx --show-sdk-path)
toolchain=$(dirname "$(dirname "$(dirname "$(xcrun --find swiftc)")")")
xcode=$(xcodebuild -version | awk '/Build version/ { print $3 }')
work=.build/release-widget
dist=dist
if $fleet; then
  work=$release_root/work
  dist=$release_root/apps
fi
app="$dist/deskdash Widgets.app"
appex="$app/Contents/PlugIns/DeskDashWidgets.appex"
feeder="$app/Contents/Helpers/deskdash Feeder.app"
archs="arm64 x86_64"
if ! $fleet; then rm -rf "$work" "$app"; fi
mkdir -p "$work" "$dist"

# Each part once per architecture, the same steps as scripts/build-widget.sh, then joined with lipo.
for arch in $archs; do
  target=$arch-apple-macos14.0
  w=$work/$arch
  mkdir -p "$w/intents"
  echo "building for $arch"
  scratch=$work/swiftpm-$arch
  if $fleet && ! $preview_fleet; then scratch=.build/fleet-swiftpm-$arch; fi
  spm="swift build -c release --triple $arch-apple-macosx14.0 --scratch-path $scratch"
  if $preview_fleet; then spm="$spm --jobs 2"; fi
  $spm
  cp "$($spm --show-bin-path)/deskdash" "$w/deskdash"  # where it lands differs between SwiftPM's build systems
  [ "$(lipo -archs "$w/deskdash")" = "$arch" ] || { echo "the feeder built for $arch is $(lipo -archs "$w/deskdash")" >&2; exit 1; }
  xcrun swiftc -O -parse-as-library -D WIDGET_PREVIEW -target "$target" -sdk "$sdk" \
    Widget/Host/*.swift Widget/Extension/*.swift $WIDGET_SHARED -o "$w/deskdash-widgets"
  # The extension and its App Intent metadata (TurnPage): see scripts/build-widget.sh.
  printf '%s' '["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutsProvider","DynamicOptionsProvider"]' \
    > "$w/intents/protocols.json"
  for f in Widget/Extension/*.swift $WIDGET_SHARED; do echo "$PWD/$f"; done > "$w/intents/sources.txt"
  echo "$PWD/$w/intents/DeskDashWidgets.swiftconstvalues" > "$w/intents/consts.txt"
  xcrun swiftc -O -wmo -parse-as-library -application-extension -target "$target" -sdk "$sdk" -module-name DeskDashWidgets \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -emit-const-values-path "$w/intents/DeskDashWidgets.swiftconstvalues" \
    -Xfrontend -const-gather-protocols-file -Xfrontend "$w/intents/protocols.json" \
    Widget/Extension/*.swift $WIDGET_SHARED -o "$w/DeskDashWidgets"
  mkdir -p "$w/metadata"
  xcrun appintentsmetadataprocessor --output "$w/metadata" \
    --toolchain-dir "$toolchain" --module-name DeskDashWidgets \
    --sdk-root "$sdk" --xcode-version "$xcode" \
    --platform-family macOS --deployment-target 14.0 --target-triple "$target" \
    --source-file-list "$w/intents/sources.txt" --swift-const-vals-list "$w/intents/consts.txt" \
    --binary-file "$w/DeskDashWidgets" --quiet-warnings 2>&1 | grep -v "^20.*appintentsmetadataprocessor" || true
  [ -d "$w/metadata/Metadata.appintents" ] || { echo "no App Intents metadata for $arch: clicks would not turn pages" >&2; exit 1; }
done
# The metadata describes the Swift source, not the machine code: one copy goes into the bundle. The two usually list the
# same entries in another order (checked for 0.1.0); a real difference would be a page-turn intent missing on Intel.
diff -r "$work/arm64/metadata" "$work/x86_64/metadata" >/dev/null 2>&1 \
  || echo "note: the App Intents metadata of arm64 and x86_64 differ (usually only in order); the bundle carries arm64's" >&2

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Library/LaunchAgents" \
  "$appex/Contents/MacOS" "$appex/Contents/Resources" "$feeder/Contents/MacOS"
lipo -create "$work/arm64/deskdash-widgets" "$work/x86_64/deskdash-widgets" -output "$app/Contents/MacOS/deskdash-widgets"
lipo -create "$work/arm64/DeskDashWidgets" "$work/x86_64/DeskDashWidgets" -output "$appex/Contents/MacOS/DeskDashWidgets"
lipo -create "$work/arm64/deskdash" "$work/x86_64/deskdash" -output "$feeder/Contents/MacOS/deskdash"
cp -R "$work/arm64/metadata/Metadata.appintents" "$appex/Contents/Resources/"

cp Widget/Host-Info.plist "$app/Contents/Info.plist"
cp Widget/Icon/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
# MIT asks that every copy carry the license: the app holds it, and so does the zip (below).
cp LICENSE THIRD-PARTY-NOTICES.md "$app/Contents/Resources/"
# The welcome's picture, and the two scripts it puts in ~/.local/state/deskdash/hooks for Claude's plan limits.
cp Widget/Host/Resources/*.png "$app/Contents/Resources/"
mkdir -p "$app/Contents/Resources/hooks"
cp hooks/claude-statusline.sh hooks/claude-usage.sh "$app/Contents/Resources/hooks/"
cp Widget/Feeder-Agent.plist "$app/Contents/Library/LaunchAgents/local.deskdash.widgets.agent.plist"
cp Widget/Extension-Info.plist "$appex/Contents/Info.plist"
# The words, in both bundles (the feeder reads the app's): Widget/Words, docs/translating.md.
copy_words "$app/Contents/Resources" "$app/Contents/Info.plist"
copy_words "$appex/Contents/Resources" "$appex/Contents/Info.plist"
cp Support/Info.plist "$feeder/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.deskdash.widgets.feeder "$feeder/Contents/Info.plist"
plutil -replace CFBundleName -string "DeskDash Feeder" "$feeder/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string "DeskDash Feeder" "$feeder/Contents/Info.plist"
mkdir -p "$feeder/Contents/Resources"
cp Widget/Icon/AppIcon.icns "$feeder/Contents/Resources/"
plutil -replace LSBackgroundOnly -bool true "$feeder/Contents/Info.plist"
for plist in "$app/Contents/Info.plist" "$appex/Contents/Info.plist" "$feeder/Contents/Info.plist"; do
  plutil -replace CFBundleShortVersionString -string "$version" "$plist"
  plutil -replace CFBundleVersion -string "$build" "$plist"
  stamp_mac "$plist"
  if $fleet; then plutil -replace DeskdashRelease -integer "$build" "$plist"; fi
  plutil -lint -s "$plist"
done
plutil -lint -s "$app/Contents/Library/LaunchAgents/local.deskdash.widgets.agent.plist"

# Inside out: what a bundle holds is signed before the bundle. --options runtime is the hardened runtime.
sign() {  # identity, entitlements, path; a secure timestamp for a real identity (notarization requires one)
  if [ "$1" = - ]; then
    codesign --force --options runtime --sign - --entitlements "$2" "$3"
  else
    codesign --force --timestamp --options runtime --sign "$1" --entitlements "$2" "$3"
  fi
}
if $preview_fleet; then
  identity=-
  sign - Widget/Feeder.entitlements "$feeder"
  sign - Widget/Extension.entitlements "$appex"
  assemble_fleet
  echo "Verified private preview in $dist. Ad hoc only. Nothing installed or published."
  exit 0
fi
if $unsigned; then
  stand_in=${DESKDASH_WIDGET_SIGN_IDENTITY:--}
  sign "$stand_in" Widget/Feeder.entitlements "$feeder"
  sign "$stand_in" Widget/Extension.entitlements "$appex"
  sign "$stand_in" Widget/Host.entitlements "$app"
  codesign --verify --deep --strict "$app"
  echo "assembled $app (deskdash Widgets $version, build $build; $archs), signed with the stand-in \"$stand_in\".
Not notarized and not for handing out: a downloaded copy of it would not open. The release is scripts/release-widget.sh."
  exit 0
fi

sign "$identity" Widget/Feeder.entitlements "$feeder"
sign "$identity" Widget/Extension.entitlements "$appex"
if $fleet; then
  publish_fleet
  exit 0
fi
sign "$identity" Widget/Host.entitlements "$app"
codesign --verify --deep --strict --verbose=2 "$app"

# Notarize: send a zip of the app, wait for Apple's verdict, then staple the ticket to the app itself, so it opens
# without asking Apple again (offline too).
upload="$work/notarize.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$upload"
echo "sending it to Apple's notary service (usually a few minutes)"
result=$(xcrun notarytool submit "$upload" --keychain-profile "$profile" --wait 2>&1) || true
printf '%s\n' "$result"
if ! printf '%s\n' "$result" | grep -q "status: Accepted"; then
  id=$(printf '%s\n' "$result" | awk '/^ *id:/ { print $2; exit }')
  echo "release-widget.sh: Apple did not accept it." >&2
  [ -n "$id" ] && echo "Its reasons: xcrun notarytool log $id --keychain-profile \"$profile\"" >&2
  exit 1
fi
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"

zip="$dist/deskdash-Widgets-$version.zip"
rm -f "$zip" "$zip.sha256"
# The zip holds the app with the license and notices beside it (Archive Utility unzips them into one folder).
pack="$work/zip"
rm -rf "$pack"; mkdir -p "$pack"
ditto "$app" "$pack/deskdash Widgets.app"
cp LICENSE "$pack/LICENSE.txt"
cp THIRD-PARTY-NOTICES.md "$pack/THIRD-PARTY-NOTICES.md"
ditto -c -k --sequesterRsrc "$pack" "$zip"
(cd "$dist" && shasum -a 256 "$(basename "$zip")" > "$(basename "$zip").sha256")
echo "ready: $zip
       $(cat "$zip.sha256")
Not published: attach both files to a GitHub release by hand (docs/releasing.md)."
