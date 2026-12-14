#!/bin/sh
# Synthetic channel only. No signing, upload, mounting or installation.
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
root=$(mktemp -d "$PWD/.build/test-publisher.XXXXXXXX")
tool="$root/publisher"
xcrun swiftc -parse-as-library Updater/Channel.swift scripts/FleetPublisher.swift -o "$tool"
channel="$root/private channel"
input="$root/input"
printf 'abc' > "$input"
hash=$(shasum -a 256 "$input" | cut -d ' ' -f 1)
reject() {
  if "$tool" "$@" 2>"$root/error"; then echo "Unexpected acceptance"; exit 1; fi
  grep -q 'publication stopped' "$root/error"
}
[ "$("$tool" "$channel" 1)" = empty ]
[ ! -e "$channel" ]
"$tool" "$channel" 1 empty "$input" "$hash"
cmp "$input" "$channel/deskdash-1.dmg"
before=$("$tool" "$channel" 3)
[ "$before" = "1-$hash" ]
reject "$channel" 1
"$tool" "$channel" 2 "$before" "$input" "$hash"
cp "$channel/latest.json" "$root/baseline"
reject "$channel" 3 "$before" "$input" "$hash"
reject "$channel" 3 "2-$hash" "$input" "$(printf '%064d' 0)"
[ ! -e "$channel/deskdash-3.dmg" ]
ln -s "$input" "$channel/deskdash-3.dmg"
reject "$channel" 3 "2-$hash" "$input" "$hash"
touch "$channel/.latest.json.icloud"
reject "$channel" 4
reject "$channel" 4 "2-$hash" "$input" "$hash"
cmp "$root/baseline" "$channel/latest.json"
mv "$channel/.latest.json.icloud" "$root/placeholder"
mv "$channel/latest.json" "$root/previous"
ln -s "$root/previous" "$channel/latest.json"
reject "$channel" 4
ln -s "$channel" "$root/link"
reject "$root/link" 4
cmp "$root/previous" "$root/baseline"
echo "PASS: initial and successive publication, stale build, concurrent release, digest, collisions, placeholder and links"
for n in 1 2 3; do
  race="$root/race-$n"
  mkdir "$race"
  "$tool" "$race" 10 empty "$input" "$hash" 2>"$root/first" &
  first=$!
  "$tool" "$race" 11 empty "$input" "$hash" 2>"$root/second" &
  second=$!
  a=0; b=0
  wait "$first" || a=$?
  wait "$second" || b=$?
  case "$a:$b" in
    0:1) winner=10; other=11 ;;
    1:0) winner=11; other=10 ;;
    *) echo "Expected one successful writer, got $a:$b"; exit 1 ;;
  esac
  [ "$("$tool" "$race" 12)" = "$winner-$hash" ]
  cmp "$input" "$race/deskdash-$winner.dmg"
  [ ! -e "$race/deskdash-$other.dmg" ]
done
echo "PASS: two competing publisher processes, one image per index"
