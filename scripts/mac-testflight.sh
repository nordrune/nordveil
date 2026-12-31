#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-only
#
# Archives a signed Release build of main and uploads it to App Store Connect for TestFlight.
#
#   scripts/mac-testflight.sh
#
# The API key comes from $ASC_ENV, or else ~/.config/apple/asc.env. See load_asc_auth.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/mac-common.sh
source scripts/mac-common.sh

APP_NAME="${APP_NAME:-Nordveil}"
ARCHIVE_PATH="${ARCHIVE_PATH:-build/$APP_NAME-AppStore.xcarchive}"
EXPORT_PATH="${EXPORT_PATH:-build/appstore-export}"

require_macos
require_core
require_team
# The build must match a published commit, because every recipient may ask for its source.
[ "$(git branch --show-current)" = main ] || die "switch to main first"
[ -z "$(git status --porcelain)" ] || die "commit your changes first"
load_asc_auth
[ "${#ASC_AUTH_ARGS[@]}" -gt 0 ] \
  || die "set ASC_KEY_PATH, ASC_KEY_ID, and ASC_ISSUER_ID for the App Store Connect API key"
make release-gate
make gen WITH_OTA=NO
rm -rf "$ARCHIVE_PATH" "$EXPORT_PATH"

echo "=== Archiving $APP_NAME ==="
xcodebuild archive \
  -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" -configuration Release \
  -destination "generic/platform=iOS" -archivePath "$ARCHIVE_PATH" \
  -derivedDataPath "${DERIVED_DATA:-build/DerivedData}" \
  -allowProvisioningUpdates \
  CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
  COMPILER_INDEX_STORE_ENABLE=NO \
  OTA_CONDITIONS= OTA_META_URL= OTA_COMMIT= \
  "${ASC_AUTH_ARGS[@]}" 2>&1 | run_beautify

app="$ARCHIVE_PATH/Products/Applications/$APP_NAME.app"
info="$app/Info.plist"
for key in OTA_META_URL OTA_COMMIT; do
  ! plist_value "$info" "$key" >/dev/null 2>&1 \
    || die "the archive carries $key: the updater overlay must stay out of TestFlight builds"
done
! grep -q itms-services "$app/$APP_NAME" || die "the archive contains the personal updater"

require_share_extension "$app"

echo "=== Uploading to App Store Connect ==="
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE_PATH" -exportPath "$EXPORT_PATH" \
  -exportOptionsPlist Config/ExportOptions-AppStore.plist \
  -allowProvisioningUpdates \
  "${ASC_AUTH_ARGS[@]}" 2>&1 | run_beautify

echo "ok: uploaded $(plist_value "$info" CFBundleShortVersionString)" \
  "($(plist_value "$info" CFBundleVersion)). Processing takes a few minutes."
