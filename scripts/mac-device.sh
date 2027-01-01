#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-only
#
# Builds for a paired iPhone, installs it, launches it, and checks that it is alive 4 seconds later.
#
#   CONFIG=Release|Debug DEVICE_ID=<udid> scripts/mac-device.sh

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/mac-common.sh
source scripts/mac-common.sh

app="${APP_NAME:-Nordveil}"
config="${CONFIG:-Release}"
device="${DEVICE_ID:-}"
derived="${DERIVED_DATA:-build/DerivedData}"

[ "$config" = Release ] || [ "$config" = Debug ] || die "CONFIG must be Release or Debug"
require_macos
require_core
require_team
load_asc_auth

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

if [ -z "$device" ]; then
  xcrun devicectl list devices --json-output "$tmp/devices.json" >/dev/null
  device="$(python3 scripts/pick_device.py "$tmp/devices.json")" \
    || die "check xcrun devicectl list devices"
fi

make gen
echo "=== Building $app ($config) for $device ==="
xcodebuild build \
  -project "$app.xcodeproj" -scheme "$app" -configuration "$config" \
  -destination "id=$device" -derivedDataPath "$derived" \
  -allowProvisioningUpdates \
  CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
  COMPILER_INDEX_STORE_ENABLE=NO \
  ${ASC_AUTH_ARGS[@]+"${ASC_AUTH_ARGS[@]}"} 2>&1 | run_beautify

product="$derived/Build/Products/$config-iphoneos/$app.app"
require_share_extension "$product"
bundle="$(plist_value "$product/Info.plist" CFBundleIdentifier)"
echo "=== Installing $bundle, $(du -sh "$product" | cut -f1 | tr -d ' ') ==="
xcrun devicectl device install app --device "$device" "$product"
xcrun devicectl device process launch --device "$device" --terminate-existing \
  --json-output "$tmp/launch.json" "$bundle" >/dev/null
pid="$(python3 -c '
import json, sys
print((json.load(open(sys.argv[1]))["result"].get("process") or {}).get("processIdentifier") or "")
' "$tmp/launch.json")"
[ -n "$pid" ] || die "the launch reported no process ID"

# sleep-ok: the app has to survive its first 4 seconds
sleep 4
xcrun devicectl device info processes --device "$device" --json-output "$tmp/processes.json" >/dev/null
python3 - "$tmp/processes.json" "$pid" <<'PY' || die "$app (PID $pid) stopped within 4 seconds"
import json, sys

running = json.load(open(sys.argv[1]))["result"].get("runningProcesses", [])
sys.exit(not any(p.get("processIdentifier") == int(sys.argv[2]) for p in running))
PY
echo "ok: $bundle is installed and alive (PID $pid)"
