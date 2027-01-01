# Agent guide

Nordveil: unofficial third-party AGPL-3.0 iOS client on the untouched upstream SimpleX core. Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) before changing the bridge, the pin, or notifications.

## Hard boundaries

- No custom crypto and no protocol changes. The core does both. Fix core problems upstream, then move the pin.
- Never patch, vendor, or commit core source or binaries. `Vendor/` is build output.
- Only `CoreBridge/Live/UpstreamCoreTransport.swift` calls the C interface.
- WebRTC, CallKit, and audio routing stay in `Sources/App/Calls/`. The packages see them through `CallPorts`.
- "SimpleX" never appears in the app name, bundle ID, icon, scheme, or target names. Use it only to state compatibility.
- Never copy upstream artwork or screenshots. They are not AGPL. Upstream Swift code is AGPL, so keep its copyright notice if you adapt any.
- Decrypted content lives in `ShellModel` only. Do not log it, write it to `UserDefaults`, or cache it on disk. There are two exceptions. Opening or sharing a file and playing a video need a temporary copy. It goes through `TemporaryExports`, with complete protection, and is deleted when the sheet closes, on a purge, and at launch. Unsent drafts go through `DraftStore` into the Keychain and nowhere else, and never hold what someone else wrote.
- The share extension never links `CoreBridge` or the core, and never learns a contact or group. It leaves only what the user shared, through `PendingShareStore`.

## Work

- Run `make check` once after a code batch or before shipping. Skip it for edits to only docs, copy, or comments. On Linux it runs package tests and lint through Nix. On macOS it also builds the SwiftUI app.
- Linux tests `GlassCore` and `CoreBridge`. It only lints SwiftUI files, so a Mac must build UI changes.
- Put decisions in `GlassCore` as plain values with tests, and keep views thin.
- Lay out from `\.layoutMetrics`, never from size classes, device names, or screen bounds. Use `Space` and `Radius`.
- Glass goes on floating controls only. Respect system Light and Dark appearance (OLED true black in Dark Mode), with System / Light / Dark choice in Appearance settings.
- Every Swift, Python, and shell file carries the SPDX line.
- `project.yml` is the source of truth. Identity lives in `Config/Base.xcconfig`, and both targets derive theirs from `APP_BUNDLE_IDENTIFIER`.

## Move the pin

1. Pick a stable tag, never a beta. Update `tag`, `commit`, `released`, and `core_version` in `UPSTREAM.json`.
2. Read the upstream diff of each file under `sha256`, then update its hash.
3. Copy the WebRTC revision from upstream's `Package.resolved` into `webrtc` and `project.yml`.
4. Check that `ghc` and `cabal` still match upstream's workflow files.
5. Review `PARITY.json` against the new release, then set its `tag`. `make preflight` fails until it matches.
6. Read the symbols of each hold with `upstream` in `.upgrade-holds.json` again, then set its release. `make preflight` fails until it matches.
7. Run `make verify-pin`, then `make core` and `make build` on the Mac.
