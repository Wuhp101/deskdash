# The Foundation-only sources compiled into the widgets' app and extension as well as into the package: one list, for
# scripts/build-widget.sh and scripts/release-widget.sh (and, by hand, the command in Widget/snapshot.swift's header).
# A new shared file goes here.
WIDGET_SHARED="Sources/deskdash/WidgetConfigFile.swift Sources/deskdash/WatchSnapshot.swift Sources/deskdash/BoardAlerts.swift Sources/deskdash/LocalTools.swift Sources/deskdash/ProviderRequest.swift Sources/deskdash/WidgetFeed.swift Sources/deskdash/Meter.swift Sources/deskdash/WidgetBoards.swift Sources/deskdash/FirstRun.swift Sources/deskdash/RemoteStatus.swift Sources/deskdash/Words.swift Sources/deskdash/PhoneSettings.swift Sources/deskdash/UpdateReceipt.swift"

# The widgets' words (Widget/Words/<language>.lproj, docs/translating.md) into a bundle's Resources, and the bundle's
# Info.plist told which languages it has. Every folder there is a language: adding one needs no change here.
#   copy_words RESOURCES INFO_PLIST
copy_words() {
  langs=""
  for d in Widget/Words/*.lproj; do
    cp -R "$d" "$1/"
    langs="$langs\"$(basename "$d" .lproj)\","
  done
  plutil -replace CFBundleLocalizations -json "[${langs%,}]" "$2"
}

# Which commit this is, for the other Macs to see (RemoteStatus.Build): the short hash, "+" when the checkout has
# changes not committed, and the commit's date.
stamp() {
  commit=$(git rev-parse --short HEAD 2>/dev/null) || return 0
  git diff --quiet HEAD 2>/dev/null || commit="$commit+"
  plutil -replace DeskdashCommit -string "$commit" "$1"
  plutil -replace DeskdashCommitDate -string "$(git log -1 --format=%ct)" "$1"
}

# Pin automatic Mac reporting to the paired phone app. Keep local publisher settings out of Git.
phone_bundle_id() {
  id=${DESKDASH_PHONE_BUNDLE_ID:-}
  config="$HOME/Library/Application Support/deskdash/phone-bundle-id"
  if [ -z "$id" ] && [ -f "$config" ]; then
    id=$(cat "$config") || return 1
  fi
  [ -n "$id" ] || return 0
  case "$id" in
    *[!A-Za-z0-9.-]*|.*|*..*) echo "Invalid phone bundle identifier" >&2; return 1 ;;
    *.deskdash) printf '%s\n' "$id" ;;
    *) echo "Expected a phone bundle identifier ending in .deskdash" >&2; return 1 ;;
  esac
}

stamp_mac() {
  stamp "$1"
  (
    id=$(phone_bundle_id) || exit 1
    [ -n "$id" ] || exit 0
    plutil -replace DeskdashPhoneBundleID -string "$id" "$1"
  )
}
