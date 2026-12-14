#!/bin/sh
# Unsigned offline check by default. Only the owner runs --archive. Never uploads.
set -eu
cd "$(dirname "$0")/.."
. scripts/widget-sources.sh
[ "$#" -le 1 ] || exit 2
mode=${1:---check}
revision=$(git rev-parse --short HEAD)
clean_revision() {
  branch=$(git branch --show-current)
  head=$(git rev-parse --short HEAD)
  changes=$(git status --porcelain)
  [ "$branch" = desktop-widget ] && [ "$head" = "$revision" ] && [ -z "$changes" ] || {
    echo "TestFlight: use a clean desktop-widget checkout at $revision." >&2
    exit 1
  }
}
case "$mode" in
  --check)
    app=com.example.deskdash
    team=EXAMPLE123
    set -- CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
    ;;
  --archive)
    clean_revision
    # Read only literal identifiers, never evaluate the shell configuration or load API credentials.
    identifier() {
      awk -F= -v field="$1" '$1 == field {
        value=$2
        gsub(/^[\047"]|[\047"]$/, "", value)
        if (NF != 2 || value !~ /^[a-zA-Z0-9.-]+$/ || ++found > 1) exit 1
        print value
      } END { if (found != 1) exit 1 }' Phone/device.env || {
        echo "Set one literal $1 in Phone/device.env." >&2
        return 1
      }
    }
    team=$(identifier TEAM)
    app=$(identifier BUNDLE_ID)
    echo "Archive $revision for $app, $app.widgets and $app.watchkitapp, using iCloud.$app."
    echo "Owner only: allow Xcode automatic signing and provisioning (including creation of signing assets)."
    printf 'Type ARCHIVE to sign locally and open the archive in Xcode. No upload: '
    read -r answer
    [ "$answer" = ARCHIVE ] || exit 1
    clean_revision
    set -- -allowProvisioningUpdates
    ;;
  *) echo "Usage: scripts/testflight.sh [--check|--archive]" >&2; exit 2 ;;
esac

# UTC day since 2025, hour and minute fit CFBundleVersion's 4.2.2 limits.
number=$(python3 -I -c 'import time; d,s=divmod(int(time.time())-1735689600,86400); print(f"{d+1}.{s//3600}.{s//60%60}")')
mkdir -p .build
out=$(mktemp -d "$PWD/.build/testflight.XXXXXXXX")
archive="$out/deskdash.xcarchive"
echo "Building $number in $out"
python3 -I scripts/testflight.py generate "$out" "$app" "$team" "$number" "$revision" $WIDGET_SHARED
nice -n 10 xcodebuild -quiet -project "$out/deskdash.xcodeproj" -scheme deskdash -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$out/dd" -archivePath "$archive" -jobs 3 "$@" archive
if [ "$mode" = --check ]; then
  python3 -I scripts/testflight.py check "$out" "$app" "$team" "$number" "$revision"
  echo "Unsigned check only. Nothing uploaded."
else
  clean_revision
  python3 -I scripts/testflight.py signed "$out" "$app" "$team" "$number" "$revision"
  echo "Owner: in Xcode, choose Distribute App > App Store Connect and review before uploading."
  echo "$archive"
  open -a Xcode "$archive"
fi
