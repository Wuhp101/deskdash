# Sourced by release-widget.sh --fleet. Only the owner runs this path. Nothing is installed here.
pin_fleet_phone() {
  DESKDASH_PHONE_BUNDLE_ID=$(phone_bundle_id) || return 1
  [ -n "$DESKDASH_PHONE_BUNDLE_ID" ] || {
    echo "Set the paired phone bundle ID before building private Mac updates." >&2
    return 1
  }
}

prepare_fleet() {
  pin_fleet_phone
  [ "$(git branch --show-current)" = desktop-widget ] || { echo "Switch to desktop-widget first."; exit 1; }
  revision=$(git rev-parse HEAD)
  [ -z "$(git status --porcelain)" ] || { echo "Commit or move local changes before publishing."; exit 1; }
  cloud="$HOME/Library/Mobile Documents/com~apple~CloudDocs"
  [ -d "$cloud" ] || { echo "iCloud Drive unavailable."; exit 1; }
  channel="$cloud/deskdash Updates"
  build=$(date +%Y%m%d%H%M%S)
  mkdir -p .build
  release_root=$(mktemp -d .build/fleet.XXXXXXXX)
  publisher="$release_root/publisher"
  xcrun swiftc -parse-as-library Updater/Channel.swift scripts/FleetPublisher.swift -o "$publisher"
  baseline=$("$publisher" "$channel" "$build")
  echo "Release $build from $revision. Sign both apps and their updater, send to Apple for notarization,"
  echo "then publish to private iCloud Drive for automatic installation on enrolled Macs."
  printf 'Type PUBLISH to continue: '
  read -r answer
  [ "$answer" = PUBLISH ] || exit 1
}

notarize() {
  xcrun notarytool submit "$1" --keychain-profile "$profile" --wait --no-progress --output-format plist > "$work/$2.plist"
  if [ "$(plutil -extract status raw "$work/$2.plist")" != Accepted ]; then
    echo "Apple did not accept $2. See $work/$2.plist"; exit 1
  fi
}

assemble_fleet() {
  dock="$dist/deskdash.app"
  agent="$dist/deskdash Updates.app"
  for bundle in "$dock" "$agent"; do
    mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
    meta="$bundle/Contents/Info.plist"
    cp Support/Info.plist "$meta"
    cp Widget/Icon/AppIcon.icns "$bundle/Contents/Resources/"
    plutil -replace CFBundleVersion -string "$build" "$meta"
    plutil -replace CFBundleShortVersionString -string "$version" "$meta"
    plutil -replace DeskdashRelease -integer "$build" "$meta"
    stamp_mac "$meta"
  done
  # The feeder and the dashboard are the same executable with different arguments.
  cp "$feeder/Contents/MacOS/deskdash" "$dock/Contents/MacOS/deskdash"
  mkdir -p "$dock/Contents/Resources/Words"
  cp -R Widget/Words/*.lproj "$dock/Contents/Resources/Words/"
  if $preview_fleet; then
    team=EXAMPLE123
  else
    team=$(codesign -dv --verbose=4 "$feeder" 2>&1 | sed -n 's/^TeamIdentifier=//p')
  fi
  printf '%s\n' "$team" | grep -Eq '^[A-Z0-9]{10}$' || exit 1
  meta="$agent/Contents/Info.plist"
  plutil -replace CFBundleIdentifier -string local.deskdash.updates "$meta"
  plutil -replace CFBundleExecutable -string updates "$meta"
  plutil -replace CFBundleName -string "DeskDash Updates" "$meta"
  plutil -replace CFBundleDisplayName -string "DeskDash Updates" "$meta"
  plutil -replace PublisherTeam -string "$team" "$meta"
  copy_words "$agent/Contents/Resources" "$meta"
  for arch in $archs; do
    xcrun swiftc -O -target "$arch-apple-macos14.0" -sdk "$sdk" Updater/*.swift \
      Sources/deskdash/Words.swift Sources/deskdash/UpdateReceipt.swift -o "$work/$arch/updates"
  done
  lipo -create "$work/arm64/updates" "$work/x86_64/updates" -output "$agent/Contents/MacOS/updates"
  if $preview_fleet; then
    codesign --force --options runtime --sign - "$agent"
  else
    codesign --force --timestamp --options runtime --sign "$identity" "$agent"
  fi
  # Seal the update helper inside both outer bundles before signing them.
  for owner in "$dock" "$app"; do
    mkdir -p "$owner/Contents/Helpers"
    ditto "$agent" "$owner/Contents/Helpers/deskdash Updates.app"
  done
  sign "$identity" Widget/Feeder.entitlements "$dock"
  sign "$identity" Widget/Host.entitlements "$app"
  cp LICENSE THIRD-PARTY-NOTICES.md "$dist/"
  verify_fleet_bundles
}

verify_fleet_bundles() {
  for bundle in "$dock" "$app" "$feeder" "$appex" "$agent" \
    "$dock/Contents/Helpers/deskdash Updates.app" "$app/Contents/Helpers/deskdash Updates.app"; do
    meta="$bundle/Contents/Info.plist"
    [ "$(plutil -extract DeskdashPhoneBundleID raw "$meta")" = "$DESKDASH_PHONE_BUNDLE_ID" ] || exit 1
    [ "$(plutil -extract DeskdashRelease raw "$meta")" = "$build" ] || exit 1
    case "$bundle" in
      "$app"|"$appex") display=DeskDash ;;
      "$dock") display="DeskDash Dock" ;;
      "$feeder") display="DeskDash Feeder" ;;
      *) display="DeskDash Updates" ;;
    esac
    [ "$(plutil -extract CFBundleDisplayName raw "$meta")" = "$display" ] || {
      echo "Unexpected display name in $bundle" >&2; exit 1
    }
    if [ "$bundle" != "$appex" ]; then
      [ "$(plutil -extract CFBundleIconFile raw "$meta")" = AppIcon ] || exit 1
      cmp Widget/Icon/AppIcon.icns "$bundle/Contents/Resources/AppIcon.icns"
    fi
    binary=$(plutil -extract CFBundleExecutable raw "$meta")
    case "$(lipo -archs "$bundle/Contents/MacOS/$binary")" in
      "arm64 x86_64"|"x86_64 arm64") ;;
      *) echo "Missing universal executable in $bundle" >&2; exit 1 ;;
    esac
    codesign --verify --deep --strict "$bundle"
  done
}

publish_fleet() {
  $preview_fleet && exit 2
  assemble_fleet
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
  "$publisher" "$channel" "$build" "$baseline" "$work/$image" "$digest"
  echo "Published $image. On a new Mac open the disk image and double-click deskdash Updates."
}
