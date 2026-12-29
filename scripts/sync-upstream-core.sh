#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-only
#
# Builds the untouched upstream Haskell core at the commit in UPSTREAM.json and packs it as
# Vendor/UpstreamCore.xcframework. Every compile step of the core is upstream's own script.
#
#   scripts/sync-upstream-core.sh verify-pin   check the tag against the pinned commit (any OS)
#   scripts/sync-upstream-core.sh build        build and pack (Apple Silicon macOS)

set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pin() {
  python3 -c '
import json, sys
value = json.load(open(sys.argv[1]))
for key in sys.argv[2].split("."):
    value = value[key]
print(value)' "$root/UPSTREAM.json" "$1"
}
# shellcheck source=scripts/mac-common.sh
source "$root/scripts/mac-common.sh"

repo="$(pin repo)"
tag="$(pin tag)"
commit="$(pin commit)"

verify_pin() {
  local refs peeled
  refs="$(git ls-remote "$repo" "refs/tags/$tag" "refs/tags/$tag^{}")"
  peeled="$(awk '$2 ~ /\^\{\}$/ {print $1}' <<<"$refs")"
  [ -n "$peeled" ] || peeled="$(awk 'NR == 1 {print $1}' <<<"$refs")"
  [ "$peeled" = "$commit" ] || die "$tag is ${peeled:-missing} upstream, but the pin is $commit"
  echo "ok: $tag is $commit"
}

check_hashes() {
  python3 - "$root/UPSTREAM.json" "$1" <<'PY'
import hashlib, json, pathlib, sys

pins = json.load(open(sys.argv[1]))["sha256"]
source = pathlib.Path(sys.argv[2])
bad = [p for p, want in pins.items()
       if hashlib.sha256((source / p).read_bytes()).hexdigest() != want]
if bad:
    sys.exit("error: upstream files differ from the pin: " + ", ".join(bad))
PY
}

require_toolchain() {
  [ "$(uname -sm)" = "Darwin arm64" ] || die "the iOS core builds only on an Apple Silicon Mac"
  local want_ghc want_cabal formula
  want_ghc="$(pin linkage.ghc)"
  want_cabal="$(pin linkage.cabal)"
  for tool in git ghc ghc-pkg cabal brew xcodebuild libtool nm zip; do
    command -v "$tool" >/dev/null || die "missing $tool (see docs/ARCHITECTURE.md, Build the core)"
  done
  [ "$(ghc --numeric-version)" = "$want_ghc" ] \
    || die "need GHC $want_ghc with a small address space (see docs/ARCHITECTURE.md, Build the core)"
  require_small_address_space_ghc
  [ "$(cabal --numeric-version)" = "$want_cabal" ] \
    || die "need cabal $want_cabal: ghcup install cabal $want_cabal && ghcup set cabal $want_cabal"
  for formula in openssl@3 libffi gmp; do
    brew --prefix --installed "$formula" >/dev/null 2>&1 || die "missing: brew install $formula"
  done
}

fetch_source() {
  local source="$1"
  if [ ! -d "$source/.git" ]; then
    git init -q "$source"
    git -C "$source" remote add origin "$repo"
  fi
  git -C "$source" fetch -q --depth 1 origin "refs/tags/$tag"
  [ "$(git -C "$source" rev-parse 'FETCH_HEAD^{commit}')" = "$commit" ] \
    || die "$tag no longer points at $commit"
  git -C "$source" checkout -q --detach "$commit"
}

require_untouched() {
  [ -z "$(git -C "$1" status --porcelain)" ] || die "the upstream checkout has local changes: $1"
  check_hashes "$1"
}

pack_slice() {
  local source="$1" libs="$2" sdk="$3" target="$4" out="$5"
  local shim="$source/apps/ios/SimpleXChat"
  mkdir -p "$out"
  xcrun --sdk "$sdk" clang -target "$target" -O2 -c "$shim/hs_init.c" -o "$out/hs_init.o"
  xcrun --sdk "$sdk" clang -target "$target" -O2 -fobjc-arc -c "$shim/objc.m" -o "$out/objc.o"
  xcrun libtool -static -o "$out/libUpstreamCore.a" \
    "$libs"/libgmp.a "$libs"/libffi.a "$libs"/libgmpxx.a "$libs"/libHSsimplex-chat-*.a \
    "$out/hs_init.o" "$out/objc.o"
  require_small_address_space_library "$out/libUpstreamCore.a"
}

build() {
  require_toolchain
  local work source home package stage
  work="${CORE_WORK_DIR:-$HOME/Library/Caches/nordveil-core}/$commit"
  source="$work/source"
  home="$work/home"
  package="$home/Downloads/$(pin linkage.package)"
  stage="$work/stage"
  mkdir -p "$source" "$home/Downloads"

  fetch_source "$source"
  require_untouched "$source"
  export MACOSX_DEPLOYMENT_TARGET=15.0
  (cd "$source" && "$(pin linkage.build_script)" "$package")
  # Upstream's prepare step reads ~/Downloads, so give it a private home.
  (cd "$source" && HOME="$home" "$(pin linkage.retag_script)")
  require_untouched "$source"

  rm -rf "$stage"
  mkdir -p "$stage/Headers" "$root/Vendor"
  cp "$source"/apps/ios/SimpleXChat/{SimpleX.h,hs_init.h,objc.h} "$stage/Headers/"
  cat >"$stage/Headers/module.modulemap" <<'MAP'
module CUpstreamCore {
  header "SimpleX.h"
  header "hs_init.h"
  header "objc.h"
  export *
}
MAP
  pack_slice "$source" "$source/apps/ios/Libraries/ios" iphoneos \
    arm64-apple-ios27.0 "$stage/ios"
  pack_slice "$source" "$source/apps/ios/Libraries/sim" iphonesimulator \
    arm64-apple-ios27.0-simulator "$stage/sim"

  rm -rf "$root/Vendor/UpstreamCore.xcframework"
  xcodebuild -create-xcframework \
    -library "$stage/ios/libUpstreamCore.a" -headers "$stage/Headers" \
    -library "$stage/sim/libUpstreamCore.a" -headers "$stage/Headers" \
    -output "$root/Vendor/UpstreamCore.xcframework"

  {
    echo "upstream: $repo $tag $commit"
    echo "ghc: $(ghc --numeric-version), cabal: $(cabal --numeric-version)"
    echo "ghc-rts: small-address-space"
    xcodebuild -version
    brew list --versions openssl@3 libffi gmp
    (cd "$root/Vendor" && find UpstreamCore.xcframework -type f -print0 | sort -z | xargs -0 shasum -a 256)
  } >"$root/Vendor/PROVENANCE.txt"
  echo "ok: Vendor/UpstreamCore.xcframework from $tag. Next: make gen"
}

case "${1:-}" in
  verify-pin) verify_pin ;;
  build) build ;;
  *) die "usage: $0 verify-pin|build" ;;
esac
