#!/bin/sh
# Draws every widget page and board in every size and stops at the first that cannot be drawn, so a build that would
# leave a widget blank is not released. Once as it is, once with the live clock as wide as macOS can measure it, and
# in the empty states. release-widget.sh runs it before it builds; the pictures are thrown away.
#
#   scripts/check-widget-drawing.sh
set -eu
cd "$(dirname "$0")/.."
. scripts/widget-sources.sh

work=$(mktemp -d "${TMPDIR:-/tmp}/deskdash-drawing.XXXXXX")
trap 'rm -rf "${work:?}"' EXIT
xcrun swiftc -D SNAPSHOT -parse-as-library Widget/Extension/*.swift $WIDGET_SHARED Widget/snapshot.swift -o "$work/snapshot"

draw() {
  name=$1; shift
  mkdir -p "$work/$name"
  if ! "$work/snapshot" "$work/$name" "$@" > "$work/$name.log" 2>&1; then
    echo "the widgets cannot be drawn ($name):" >&2
    tail -5 "$work/$name.log" >&2
    exit 1
  fi
  ls "$work/$name"/*.png > /dev/null  # it ended well but drew nothing
}
draw pages
draw boards boards
draw wide-clock --wide-clock
draw wide-clock-boards boards --wide-clock
draw no-feed --no-feed
draw empty --empty
draw stale --stale
echo "every widget page draws"
