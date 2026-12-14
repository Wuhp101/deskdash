#!/bin/sh
# Synthetic publisher settings only. Never call prepare_fleet or contact a channel.
set -eu
cd "$(dirname "$0")/.."
. scripts/widget-sources.sh
. scripts/fleet.sh
mkdir -p .build
HOME=$(mktemp -d "$PWD/.build/pairing.XXXXXXXX")
export HOME
unset DESKDASH_PHONE_BUNDLE_ID
settings="$HOME/Library/Application Support/deskdash"
mkdir -p "$settings"
file="$settings/phone-bundle-id"
meta="$HOME/Info.plist"
cp Support/Info.plist "$meta"
stamp_mac "$meta"
if plutil -extract DeskdashPhoneBundleID raw "$meta" >/dev/null 2>&1; then exit 1; fi
if pin_fleet_phone 2>/dev/null; then exit 1; fi
for invalid in '' '.example.deskdash' 'demo..deskdash' 'demo/other.deskdash' 'example.other' 'example.deskdash.widgets'; do
  printf '%s\n' "$invalid" > "$file"
  if pin_fleet_phone 2>/dev/null; then exit 1; fi
done
printf '%s\n' 'example.first.deskdash' > "$file"
pin_fleet_phone
printf '%s\n' 'example.second.deskdash' > "$file"
stamp_mac "$meta"
[ "$(plutil -extract DeskdashPhoneBundleID raw "$meta")" = example.first.deskdash ]
DESKDASH_PHONE_BUNDLE_ID=example.explicit.deskdash
pin_fleet_phone
stamp_mac "$meta"
[ "$(plutil -extract DeskdashPhoneBundleID raw "$meta")" = example.explicit.deskdash ]
for option in --fleet --check --unsigned; do
  if scripts/release-widget.sh --preview-fleet "$option"; then exit 1; else [ "$?" -eq 2 ]; fi
done
echo "PASS: missing, invalid, pinned and explicit pairing, isolated preview flags"
