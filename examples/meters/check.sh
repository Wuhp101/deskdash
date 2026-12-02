#!/bin/sh
# Checks the example meter scripts as far as can be done without keys: their shell syntax, the plist, and each script
# run on its made-up response (--fixture) into a scratch folder, whose files `deskdash meters` must then read without a
# problem. It never calls a vendor and needs no key. From the repository's root, after `swift build -c release`:
#
#   examples/meters/check.sh [path/to/deskdash]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
deskdash=${1:-$here/../../.build/release/deskdash}
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
# A config that leaves Claude and Codex out, so only the scratch folder's files are listed.
printf '{"limits": {"claude": "", "codex": ""}}\n' > "$scratch/config.json"
mkdir "$scratch/meters"
failed=0

plutil -lint -s "$here/local.deskdash.meter.example.plist" || failed=1
for script in "$here"/*.sh; do
  name=$(basename "$script" .sh)
  [ "$name" = check ] && continue
  sh -n "$script" || { echo "FAIL $name: shell syntax"; failed=1; continue; }
  if DESKDASH_METERS_DIR="$scratch/meters" sh "$script" --fixture "$here/$name.fixture.json"; then
    echo "ok   $name"
  else
    echo "FAIL $name: did not write from its fixture"; failed=1
  fi
done
# A response of the wrong shape must fail, and leave no file.
for script in "$here"/*.sh; do
  name=$(basename "$script" .sh)
  [ "$name" = check ] && continue
  echo '{"error": {"message": "made up"}}' > "$scratch/bad.json"
  if DESKDASH_METERS_DIR="$scratch/bad" sh "$script" --fixture "$scratch/bad.json" 2>/dev/null; then
    echo "FAIL $name: accepted a response without data"; failed=1
  elif [ -n "$(ls -A "$scratch/bad" 2>/dev/null)" ]; then
    echo "FAIL $name: left a file behind"; failed=1
  fi
done

report=$("$deskdash" meters --config "$scratch/config.json" --dir "$scratch/meters")
printf '%s\n' "$report"
count=$(ls "$scratch/meters"/*.json | wc -l | tr -d ' ')
printf '%s\n' "$report" | grep -q ': 1 meter$' || failed=1
[ "$(printf '%s\n' "$report" | grep -c ': 1 meter$')" = "$count" ] || { echo "FAIL: a file did not read as one meter without problems"; failed=1; }
[ "$failed" = 0 ] && echo "all example scripts check out (against their made-up responses only)"
exit "$failed"
