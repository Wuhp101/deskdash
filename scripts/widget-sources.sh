# The Foundation-only sources compiled into the widgets' app and extension as well as into the package: one list, for
# scripts/build-widget.sh and scripts/release-widget.sh (and, by hand, the command in Widget/snapshot.swift's header).
# A new shared file goes here.
WIDGET_SHARED="Sources/deskdash/BoardAlerts.swift Sources/deskdash/LocalTools.swift Sources/deskdash/ProviderRequest.swift Sources/deskdash/WidgetFeed.swift Sources/deskdash/Meter.swift Sources/deskdash/WidgetBoards.swift Sources/deskdash/FirstRun.swift Sources/deskdash/RemoteStatus.swift Sources/deskdash/Words.swift Sources/deskdash/PhoneSettings.swift Sources/deskdash/UpdateReceipt.swift"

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
