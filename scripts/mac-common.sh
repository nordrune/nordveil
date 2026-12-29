# shellcheck shell=bash
# SPDX-License-Identifier: AGPL-3.0-only
# Sourced by the mac-*.sh scripts from the repo root, and by sync-upstream-core.sh.

die() { echo "error: $*" >&2; exit 1; }

require_macos() {
  [ "$(uname -s)" = Darwin ] || die "$0 needs macOS with Xcode"
}

# GHC's default runtime reserves 256 GiB of address space at launch. macOS and the Simulator allow
# that, but a physical iPhone ends the app.
require_small_address_space_ghc() {
  local dir header=""
  for dir in $(ghc-pkg field rts include-dirs --simple-output); do
    [ -f "$dir/ghcautoconf.h" ] || continue
    header="$dir/ghcautoconf.h"
    if grep -Eq '^[[:space:]]*#[[:space:]]*define[[:space:]]+USE_LARGE_ADDRESS_SPACE[[:space:]]+1([^0-9]|$)' "$header"; then
      die "this GHC reserves 256 GiB at launch, which iOS rejects: build it with" \
        "--disable-large-address-space (see docs/ARCHITECTURE.md, Build the core)"
    fi
  done
  [ -n "$header" ] || die "no ghcautoconf.h in the include-dirs of the rts package (ghc-pkg field rts include-dirs)"
}

# awk reads all of nm's output. An early exit, as with grep -q, would fail the pipe and hide a match.
require_small_address_space_library() {
  local symbols
  symbols="$(nm -gU "$1" | awk '
    $NF == "_mblock_address_space" || $NF == "_osReserveHeapMemory" { print $NF }' | sort -u | paste -sd ' ' -)" \
    || die "nm cannot read $1"
  [ -z "$symbols" ] || die "$1 reserves 256 GiB at launch, which iOS rejects ($symbols):" \
    "run make core with a small-address-space GHC 9.6.3 (see docs/ARCHITECTURE.md, Build the core)"
}

# A deployed app without the core would open to an empty shell.
require_core() {
  local library=Vendor/UpstreamCore.xcframework/ios-arm64/libUpstreamCore.a
  [ -f Vendor/UpstreamCore.xcframework/Info.plist ] || die "the core is not built: run make core"
  [ -f "$library" ] || die "the core has no device slice: run make core"
  require_small_address_space_library "$library"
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
