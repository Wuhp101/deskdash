#!/bin/sh
# Brings this Mac's deskdash up to the branch's newest build: pulls `desktop-widget` from origin (fast-forward only)
# and builds and installs what this Mac runs, the widgets (scripts/build-widget.sh) or the dock screen's service
# (scripts/build.sh, then a restart of local.deskdash), or both. The settings (config.json, pages.json, boards.json)
# are not touched. It stops, changing nothing, when the checkout has changes of its own or is on another branch.
#   scripts/update-widget.sh            (or double-click "Update deskdash.command" beside it)
set -eu
cd "$(dirname "$0")/.."
branch=desktop-widget

if [ "$(git rev-parse --abbrev-ref HEAD)" != "$branch" ]; then
  echo "This checkout is on $(git rev-parse --abbrev-ref HEAD), not $branch: nothing changed." >&2
  exit 1
fi
if ! git diff --quiet HEAD || [ -n "$(git ls-files --others --exclude-standard)" ]; then
  echo "This checkout has changes of its own (git status shows them): nothing changed." >&2
  exit 1
fi

before=$(git rev-parse --short HEAD)
git pull --ff-only origin "$branch"
after=$(git rev-parse --short HEAD)
[ "$before" = "$after" ] && echo "Already the newest: $after. Building it again anyway."

uid=$(id -u)
did=""
if launchctl print "gui/$uid/local.deskdash.widgets" >/dev/null 2>&1 || [ -d "$HOME/Applications/deskdash Widgets.app" ]; then
  scripts/build-widget.sh
  did="widgets"
fi
if launchctl print "gui/$uid/local.deskdash" >/dev/null 2>&1; then
  scripts/build.sh
  launchctl kickstart -k "gui/$uid/local.deskdash"
  did="${did:+$did and }the dock screen"
fi
[ -n "$did" ] || { echo "Neither the widgets nor the dock screen's service is installed here: built nothing." >&2; exit 1; }
echo "deskdash $after installed ($did). The other Macs see this build within a minute or two."
