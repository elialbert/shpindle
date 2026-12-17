#!/usr/bin/env bash
# Purpose: archive Shpindle (Release) and export a signed .ipa for TestFlight;
# upload it only with --upload. Setup: docs/testflight.md.
#
# Usage:
#   scripts/testflight.sh                    # build/testflight/export/*.ipa, no upload
#   scripts/testflight.sh --upload           # same, then upload to App Store Connect
#   scripts/testflight.sh DEVELOPMENT_TEAM=X # extra xcodebuild build settings
#
# Environment:
#   ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID  App Store Connect API key (all three
#                      or none; none = the account signed in to Xcode)
#   BUILD_NUMBER       default: UTC timestamp yyyymmddHHMM
#   DERIVED_DATA       default: .derived
set -euo pipefail

cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

UPLOAD=0
SETTINGS=()
for arg in "$@"; do
  case "$arg" in
    --upload) UPLOAD=1 ;;
    [A-Z]*=*) SETTINGS+=("$arg") ;;
    *) echo "usage: scripts/testflight.sh [--upload] [BUILD_SETTING=value ...]" >&2; exit 64 ;;
  esac
done

AUTH=()
if [ -n "${ASC_KEY_PATH:-}${ASC_KEY_ID:-}${ASC_ISSUER_ID:-}" ]; then
  if [ -z "${ASC_KEY_PATH:-}" ] || [ -z "${ASC_KEY_ID:-}" ] || [ -z "${ASC_ISSUER_ID:-}" ]; then
    echo "error: set all of ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID, or none" >&2
    exit 64
  fi
  [ -f "$ASC_KEY_PATH" ] || { echo "error: no API key at $ASC_KEY_PATH" >&2; exit 66; }
  # xcodebuild requires an absolute key path.
  key="$(cd "$(dirname "$ASC_KEY_PATH")" && pwd)/$(basename "$ASC_KEY_PATH")"
  AUTH=(-authenticationKeyPath "$key" -authenticationKeyID "$ASC_KEY_ID"
        -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi

# Same version as the factory's phone deploys: project.yml's MAJOR.MINOR, patch =
# first-parent merges since that line last changed. Keep the timestamp build number:
# TestFlight already holds 2026121xxxxx builds, so a commit-count number would be lower.
if ! printf '%s\n' ${SETTINGS[@]+"${SETTINGS[@]}"} | grep -q '^MARKETING_VERSION='; then
  base=$(sed -n 's/^ *MARKETING_VERSION: *"\{0,1\}\([0-9.]*\)"\{0,1\} *$/\1/p' project.yml | head -1)
  if [[ "$base" =~ ^([0-9]+)\.([0-9]+)(\.[0-9]+)?$ ]]; then
    vbase=$(git log -1 --first-parent --format=%H -G'^ *MARKETING_VERSION:' -- project.yml)
    SETTINGS+=("MARKETING_VERSION=${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.$(git rev-list --count --first-parent "$vbase..HEAD")")
  fi
fi

BUILD_NUMBER="${BUILD_NUMBER:-$(date -u +%Y%m%d%H%M)}"
OUT="build/testflight"
ARCHIVE="$OUT/Shpindle.xcarchive"
rm -rf "$OUT"
mkdir -p "$OUT"

echo "[testflight] archiving build $BUILD_NUMBER"
xcodebuild archive \
  -project Shpindle.xcodeproj -scheme Shpindle -configuration Release \
  -destination "generic/platform=iOS" \
  -archivePath "$ARCHIVE" \
  -derivedDataPath "${DERIVED_DATA:-.derived}" \
  -allowProvisioningUpdates ${AUTH[@]+"${AUTH[@]}"} \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" ${SETTINGS[@]+"${SETTINGS[@]}"}

export_archive() { # <options plist> <output dir>
  xcodebuild -exportArchive -archivePath "$ARCHIVE" \
    -exportOptionsPlist "$1" -exportPath "$2" \
    -allowProvisioningUpdates ${AUTH[@]+"${AUTH[@]}"}
}

export_archive scripts/ExportOptions.plist "$OUT/export"
ipa="$(find "$OUT/export" -name '*.ipa' -print -quit)"
[ -n "$ipa" ] || { echo "error: export produced no .ipa" >&2; exit 1; }
echo "[testflight] signed .ipa: $ipa (build $BUILD_NUMBER)"

if [ "$UPLOAD" -eq 0 ]; then
  echo "[testflight] not uploaded (pass --upload)"
  exit 0
fi

cp scripts/ExportOptions.plist "$OUT/UploadOptions.plist"
/usr/libexec/PlistBuddy -c "Set :destination upload" "$OUT/UploadOptions.plist"
export_archive "$OUT/UploadOptions.plist" "$OUT/upload"
echo "[testflight] uploaded build $BUILD_NUMBER"
