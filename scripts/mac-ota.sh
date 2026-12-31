#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-only
#
# Archives a signed Release build and publishes it on an optional self-hosted OTA target.
#
#   scripts/mac-ota.sh                build, upload, verify
#   SKIP_BUILD=1 scripts/mac-ota.sh   upload the last export again
#
# The target comes from the environment, then from the gitignored Config/Local.ota.sh.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/mac-common.sh
source scripts/mac-common.sh

APP_NAME="${APP_NAME:-Nordveil}"
APP_SLUG="${APP_SLUG:-nordveil}"
ARCHIVE_PATH="${ARCHIVE_PATH:-build/$APP_NAME-OTA.xcarchive}"
EXPORT_PATH="${EXPORT_PATH:-build/ota-export}"

ipa="$EXPORT_PATH/$APP_NAME.ipa"
manifest="$EXPORT_PATH/manifest.plist"
meta="$EXPORT_PATH/meta.json"

require_macos

ota_names=(OTA_BASE_URL OTA_SSH_HOST OTA_SSH_KEY OTA_RECEIVER_CMD)
ota_preset=()
for name in "${ota_names[@]}"; do
  [ -z "${!name:-}" ] || ota_preset+=("$name=${!name}")
done
if [ -f Config/Local.ota.sh ]; then
  # shellcheck source=Config/Local.ota.example.sh
  source Config/Local.ota.sh
fi
for pair in ${ota_preset[@]+"${ota_preset[@]}"}; do
  printf -v "${pair%%=*}" %s "${pair#*=}"
done
for name in "${ota_names[@]}"; do
  [ -n "${!name:-}" ] || die "set $name in Config/Local.ota.sh (see Config/Local.ota.example.sh)"
done
while [[ "$OTA_BASE_URL" == */ ]]; do OTA_BASE_URL="${OTA_BASE_URL%/}"; done
[ -f "$OTA_SSH_KEY" ] || die "no SSH key at OTA_SSH_KEY=$OTA_SSH_KEY"

if [ "${SKIP_BUILD:-0}" = 1 ]; then
  for file in "$ipa" "$manifest" "$meta"; do
    [ -f "$file" ] || die "SKIP_BUILD=1 needs $file"
  done
else
  require_core
  require_team
  # The build must match a commit, because every recipient may ask for its source.
  [ -z "$(git status --porcelain)" ] || die "commit your changes first"
  load_asc_auth
  # WITH_OTA includes project.ota.yml, which adds OTA_META_URL and OTA_COMMIT to Info.plist.
  WITH_OTA=YES make gen
  rm -rf "$ARCHIVE_PATH" "$EXPORT_PATH"

  echo "=== Archiving $APP_NAME ==="
  xcodebuild archive \
    -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" -configuration Release \
    -destination "generic/platform=iOS" -archivePath "$ARCHIVE_PATH" \
    -derivedDataPath "${DERIVED_DATA:-build/DerivedData}" \
    -allowProvisioningUpdates \
    CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
    OTA_COMMIT="$(git rev-parse --short HEAD)" \
    COMPILER_INDEX_STORE_ENABLE=NO \
    ${ASC_AUTH_ARGS[@]+"${ASC_AUTH_ARGS[@]}"} 2>&1 | run_beautify

  info="$ARCHIVE_PATH/Products/Applications/$APP_NAME.app/Info.plist"
  [ -n "$(plist_value "$info" OTA_META_URL 2>/dev/null)" ] \
    || die "the archive has no OTA_META_URL: set it in Config/Local.xcconfig"
  [ -n "$(plist_value "$info" OTA_COMMIT 2>/dev/null)" ] \
    || die "the archive has no OTA_COMMIT"
  require_share_extension "${info%/Info.plist}"

  echo "=== Exporting ==="
  xcodebuild -exportArchive \
    -archivePath "$ARCHIVE_PATH" -exportPath "$EXPORT_PATH" \
    -exportOptionsPlist Config/ExportOptions-OTA.plist \
    -allowProvisioningUpdates \
    ${ASC_AUTH_ARGS[@]+"${ASC_AUTH_ARGS[@]}"} 2>&1 | run_beautify
  [ -f "$ipa" ] || die "the export made no $ipa"

  python3 - "$ipa" "$manifest" "$meta" "$OTA_BASE_URL/$APP_SLUG" "$APP_NAME" "$APP_SLUG" \
    "$(plist_value "$info" CFBundleIdentifier)" \
    "$(plist_value "$info" CFBundleShortVersionString)" \
    "$(plist_value "$info" CFBundleVersion)" "$(git rev-parse --short HEAD)" <<'PY'
import datetime, json, os, plistlib, sys

ipa, manifest, meta, url, name, slug, bundle, version, build, commit = sys.argv[1:]
ipa_url = f"{url}/{os.path.basename(ipa)}"
with open(manifest, "wb") as file:
    plistlib.dump({"items": [{
        "assets": [{"kind": "software-package", "url": ipa_url}],
        "metadata": {
            "bundle-identifier": bundle,
            "bundle-version": f"{version}.{build}",
            "kind": "software",
            "title": name,
        },
    }]}, file)
now = datetime.datetime.now(datetime.timezone.utc)
with open(meta, "w", encoding="utf-8") as file:
    json.dump({
        "slug": slug, "name": name, "bundleId": bundle, "version": version, "build": build,
        "commit": commit, "sizeBytes": os.path.getsize(ipa),
        "builtAt": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "ipaUrl": ipa_url, "manifestUrl": f"{url}/manifest.plist",
    }, file, indent=2)
PY
fi

# The Nix build of ssh has the post-quantum host key algorithm that the receiver requires.
ssh_bin=""
for candidate in /run/current-system/sw/bin/ssh "/etc/profiles/per-user/${USER:-}/bin/ssh"; do
  if [ -x "$candidate" ]; then
    ssh_bin="$candidate"
    break
  fi
done
[ -n "$ssh_bin" ] || ssh_bin="$(command -v ssh)"

echo "=== Uploading $(du -h "$ipa" | cut -f1 | tr -d ' ') to $OTA_SSH_HOST ==="
COPYFILE_DISABLE=1 tar -C "$EXPORT_PATH" -cf - "$APP_NAME.ipa" manifest.plist meta.json \
  | "$ssh_bin" -o BatchMode=yes -o ConnectTimeout=8 -o IdentitiesOnly=yes -o IdentityAgent=none \
    -o HostKeyAlgorithms=ssh-mldsa44-ed25519 -i "$OTA_SSH_KEY" \
    "$OTA_SSH_HOST" "$OTA_RECEIVER_CMD $APP_SLUG" \
  || die "the receiver refused the build. It must allow the slug '$APP_SLUG'. Then retry with SKIP_BUILD=1"

echo "=== Verifying $OTA_BASE_URL/$APP_SLUG/ ==="
# The page offers only post-quantum TLS, which the system curl and Python cannot do.
python=""
for candidate in "/etc/profiles/per-user/${USER:-}/bin/python3" /opt/homebrew/bin/python3 python3; do
  if "$candidate" -c 'import ssl, sys; sys.exit(ssl.OPENSSL_VERSION_INFO < (3, 5))' 2>/dev/null; then
    python="$candidate"
    break
  fi
done
[ -n "$python" ] || die "uploaded, but not verified: no Python with OpenSSL 3.5 or later"
"$python" scripts/verify_ota.py "$meta" "$OTA_BASE_URL/$APP_SLUG" || die "uploaded, but the page is not right"
echo "ok: published. Open $OTA_BASE_URL on the iPhone, or"
echo "itms-services://?action=download-manifest&url=$OTA_BASE_URL/$APP_SLUG/manifest.plist"
