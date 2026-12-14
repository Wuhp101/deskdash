#!/bin/sh
# Read-only snapshot of the private channel and the iPhone container.
set -eu
cd "$(dirname "$0")/.."
. scripts/widget-sources.sh
mkdir -p .build
tools=$(mktemp -d .build/verify-fleet.XXXXXXXX)
xcrun swiftc -parse-as-library $WIDGET_SHARED scripts/VerifyFleet.swift -o "$tools/verify"
if [ "$#" = 1 ] && [ "$1" = --self-test ]; then
  exec python3 -I scripts/test-verify-fleet.py "$tools/verify"
fi
: "${DESKDASH_PHONE_BUNDLE_ID:?Set DESKDASH_PHONE_BUNDLE_ID to the paired phone app identifier}"
exec "$tools/verify" "$@"
