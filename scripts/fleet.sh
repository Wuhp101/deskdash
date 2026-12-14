# Sourced by release-widget.sh --fleet. Only the owner runs this path. Nothing is installed here.
prepare_fleet() {
  [ "$(git branch --show-current)" = desktop-widget ] || { echo "Switch to desktop-widget first."; exit 1; }
  revision=$(git rev-parse HEAD)
  [ -z "$(git status --porcelain)" ] || { echo "Commit or move local changes before publishing."; exit 1; }
  cloud="$HOME/Library/Mobile Documents/com~apple~CloudDocs"
  [ -d "$cloud" ] || { echo "iCloud Drive unavailable."; exit 1; }
  channel="$cloud/deskdash Updates"
  build=$(date +%Y%m%d%H%M%S)
  if [ -e "$channel/latest.json" ]; then
    previous=$(plutil -extract build raw "$channel/latest.json")
    [ "$build" -gt "$previous" ] || { echo "Check the publisher clock."; exit 1; }
  elif [ -e "$channel/.latest.json.icloud" ]; then
    echo "Download latest.json from iCloud first."; exit 1
  fi
  echo "Release $build from $revision. Sign both apps and their updater, send to Apple for notarization,"
  echo "then publish to private iCloud Drive for automatic installation on enrolled Macs."
  printf 'Type PUBLISH to continue: '
  read -r answer
  [ "$answer" = PUBLISH ] || exit 1
  mkdir -p .build
  release_root=$(mktemp -d .build/fleet.XXXXXXXX)
}

notarize() {
  xcrun notarytool submit "$1" --keychain-profile "$profile" --wait --no-progress --output-format plist > "$work/$2.plist"
  if [ "$(plutil -extract status raw "$work/$2.plist")" != Accepted ]; then
    echo "Apple did not accept $2. See $work/$2.plist"; exit 1
  fi
}

publish_fleet() {
  dock="$dist/deskdash.app"
  agent="$dist/deskdash Updates.app"
  for bundle in "$dock" "$agent"; do
    mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
    meta="$bundle/Contents/Info.plist"
    cp Support/Info.plist "$meta"
    plutil -replace CFBundleVersion -string "$build" "$meta"
    plutil -replace CFBundleShortVersionString -string "$version" "$meta"
    plutil -replace DeskdashRelease -integer "$build" "$meta"
    stamp_mac "$meta"
  done
  # The feeder and the dashboard are the same executable with different arguments.
  cp "$feeder/Contents/MacOS/deskdash" "$dock/Contents/MacOS/deskdash"
  mkdir -p "$dock/Contents/Resources/Words"
  cp -R Widget/Words/*.lproj "$dock/Contents/Resources/Words/"
  team=$(codesign -dv --verbose=4 "$feeder" 2>&1 | sed -n 's/^TeamIdentifier=//p')
  printf '%s\n' "$team" | grep -Eq '^[A-Z0-9]{10}$' || exit 1
  meta="$agent/Contents/Info.plist"
  plutil -replace CFBundleIdentifier -string local.deskdash.updates "$meta"
  plutil -replace CFBundleExecutable -string updates "$meta"
  plutil -replace CFBundleName -string "deskdash Updates" "$meta"
  plutil -replace PublisherTeam -string "$team" "$meta"
  copy_words "$agent/Contents/Resources" "$meta"
  for arch in $archs; do
    xcrun swiftc -O -target "$arch-apple-macos14.0" -sdk "$sdk" Updater/*.swift \
      Sources/deskdash/Words.swift Sources/deskdash/UpdateReceipt.swift -o "$work/$arch/updates"
  done
  lipo -create "$work/arm64/updates" "$work/x86_64/updates" -output "$agent/Contents/MacOS/updates"
  codesign --force --timestamp --options runtime --sign "$identity" "$agent"
  # Seal the update helper inside both outer bundles before signing them.
  for owner in "$dock" "$app"; do
    mkdir -p "$owner/Contents/Helpers"
    ditto "$agent" "$owner/Contents/Helpers/deskdash Updates.app"
  done
  sign "$identity" Widget/Feeder.entitlements "$dock"
  sign "$identity" Widget/Host.entitlements "$app"
  cp LICENSE THIRD-PARTY-NOTICES.md "$dist/"
  ditto -c -k --sequesterRsrc "$dist" "$work/apps.zip"
  notarize "$work/apps.zip" apps
  for bundle in "$app" "$dock" "$agent"; do
    xcrun stapler staple "$bundle"
    codesign --verify --deep --strict "$bundle"
    spctl --assess --type execute "$bundle"
  done
  image="deskdash-$build.dmg"
  hdiutil create -srcfolder "$dist" -volname "deskdash $build" -format UDZO "$work/$image"
  codesign --timestamp --identifier local.deskdash.release --sign "$identity" "$work/$image"
  notarize "$work/$image" image
  xcrun stapler staple "$work/$image"
  "$agent/Contents/MacOS/updates" --validate-release "$work/$image"
  [ "$(git rev-parse HEAD)" = "$revision" ] && [ -z "$(git status --porcelain)" ] || {
    echo "Checkout changed during release. Nothing published."; exit 1
  }
  digest=$(shasum -a 256 "$work/$image" | cut -d ' ' -f 1)
  mkdir -p "$channel"
  [ ! -e "$channel/$image" ] || exit 1
  cp "$work/$image" "$channel/.$image.partial"
  cmp "$work/$image" "$channel/.$image.partial"
  mv "$channel/.$image.partial" "$channel/$image"
  printf '{"build":%s,"sha256":"%s"}\n' "$build" "$digest" > "$channel/.$build.partial"
  mv "$channel/.$build.partial" "$channel/latest.json"
  echo "Published $image. On a new Mac open the disk image and double-click deskdash Updates."
}
