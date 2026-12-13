#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
exec scripts/testflight.sh --archive
