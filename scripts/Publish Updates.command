#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
exec scripts/release-widget.sh --fleet
