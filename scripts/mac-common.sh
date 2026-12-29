# shellcheck shell=bash
# SPDX-License-Identifier: AGPL-3.0-only
# Sourced by the mac-*.sh scripts from the repo root.

die() { echo "error: $*" >&2; exit 1; }

require_macos() {
  [ "$(uname -s)" = Darwin ] || die "$0 needs macOS with Xcode"
}

# A deployed app without the core would open to an empty shell.
require_core() {
  [ -f Vendor/UpstreamCore.xcframework/Info.plist ] || die "the core is not built: run make core"
}

# The team stays out of tracked files. Xcode reads the same line through Config/Base.xcconfig.
require_team() {
  local team=""
  if [ -f Config/Local.xcconfig ]; then
    team="$(sed -nE 's/^[[:space:]]*APP_DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*([A-Z0-9]{10})[[:space:]]*$/\1/p' \
      Config/Local.xcconfig | tail -n 1)"
  fi
  [ -n "$team" ] || die "set APP_DEVELOPMENT_TEAM in Config/Local.xcconfig (see Local.xcconfig.example)"
}

# Sets ASC_AUTH_ARGS. Expand it as ${ASC_AUTH_ARGS[@]+"${ASC_AUTH_ARGS[@]}"}: macOS bash 3.2
# treats an empty array as unset under `set -u`.
load_asc_auth() {
  local asc_env="${ASC_ENV:-$HOME/.config/apple/asc.env}"
  if [ -f "$asc_env" ]; then
    # shellcheck disable=SC1090
    source "$asc_env"
  fi
  ASC_AUTH_ARGS=()
  if [ -n "${ASC_KEY_PATH:-}" ] && [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ]; then
    # shellcheck disable=SC2034
    ASC_AUTH_ARGS=(
      -authenticationKeyPath "$ASC_KEY_PATH"
      -authenticationKeyID "$ASC_KEY_ID"
      -authenticationKeyIssuerID "$ASC_ISSUER_ID"
    )
  fi
}

run_beautify() {
  if command -v xcbeautify >/dev/null 2>&1; then
    xcbeautify --disable-colored-output --quieter
  else
    cat
  fi
}

plist_value() {
  /usr/libexec/PlistBuddy -c "Print :$2" "$1"
}
