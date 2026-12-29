# Architecture

## Boundaries

```
Sources/App            entry point, scene phase, Face ID
  Packages/GlassShell  GlassShell (SwiftUI) on GlassCore (pure rules)
  CoreBridge           CoreSession, CoreTransport, CoreReply
    CoreBridge/Live    the only caller of the C interface
      Vendor/UpstreamCore.xcframework   built from the pinned upstream commit
```

- **CoreBridge** passes command strings in and JSON bytes out. It reads only the envelope (`result` or `error`, and the tag). It holds no keys beyond passing the database passphrase to the core.
- **GlassCore** has no UI imports, so its tests run on Linux.
- **GlassShell** and **CoreBridge** do not know about each other. The app connects them.

## Upstream pin

[UPSTREAM.json](../UPSTREAM.json) is the lockfile. As of 2026-12-29 it holds v7.1.10, the latest stable release, which is also the head of upstream's `stable` branch. The core at that commit still declares version 7.1.7.0, so the app and core versions differ. Trust the commit, not the number.

### How upstream links the core

- The app calls a C interface (`apps/ios/SimpleXChat/SimpleX.h`) exported by the Haskell library. Commands go in as strings, and replies and events come back as JSON.
- The core links as static archives: two `libHSsimplex-chat-*.a` files, `libffi.a`, `libgmp.a`, and `libgmpxx.a`, plus the system's `iconv` and `z`. Upstream's build script sets the CommonCrypto flags for SQLCipher and simplexmq, and packs no separate OpenSSL archive.
- Upstream does not use an XCFramework. This repo makes one from the same archives so Xcode can pick the device or Simulator slice.
- GHC does not cross-compile here. Upstream builds for arm64 macOS, then `mac2ios` rewrites the platform tag in each object to iOS or the iOS Simulator.

### There is no prebuilt iOS core for the release

- The v7.1.10 release has Android, desktop, and CLI files, but nothing for iOS.
- The CI run of that tag kept no iOS core. Its iOS job links stub libraries and only proves that the Swift code compiles.
- Newer CI runs on `master` upload an `ios-core-*` artifact. It needs a GitHub login, expires after 30 days, and comes from commits after the release (the one we looked at was 280 commits ahead). It does not match the pin.
- `scripts/ios/download-libs.sh` expects the URL of a Nix build server. We found no public one.

So the core has to be built from source on a Mac.

## Build the core

`make core` runs `scripts/sync-upstream-core.sh build`:

1. Checks for an Apple Silicon Mac with the exact GHC and cabal versions in the pin.
2. Fetches only the pinned tag and stops if it no longer resolves to the pinned commit.
3. Stops if the checkout has any local change, or if a file listed under `sha256` differs.
4. Runs upstream's own `build-core.sh` and `prepare-libs.sh`, with a private home directory so your Downloads folder stays untouched.
5. Checks again that the source is unchanged.
6. Compiles upstream's two shims, merges the archives, and creates `Vendor/UpstreamCore.xcframework`.
7. Writes `Vendor/PROVENANCE.txt` with the commit, tool versions, and hashes.

Setup on the Mac:

```sh
brew install ghcup xcodegen openssl@3 libffi gmp
ghcup install ghc 9.6.3 && ghcup set ghc 9.6.3
ghcup install cabal 3.10.2.0 && ghcup set cabal 3.10.2.0
cabal update
```

`make gen` links the core when `Vendor/` has it. Without it, `UpstreamCore.makeTransport()` returns nil and the app still builds.

**Verified on Apple Silicon:** v7.1.10 builds cleanly on Xcode 27.3 with the default SDK (no `SDKROOT` override or SDK symlink needed), packs `Vendor/UpstreamCore.xcframework` for device and Simulator, links into Debug and Release builds, and initializes an encrypted SQLite/SQLCipher core database in the Simulator. Keep dead-code stripping enabled (`-dead_strip`), as Apple's linker crashes on the full archive without it.

**Limits of reproducibility:** upstream's source and Haskell dependencies are fixed by commit and by `cabal.project`. Homebrew's `libffi`, `gmp`, and `openssl@3` are not, so two builds can differ. Compare `PROVENANCE.txt` between them. Also note that Homebrew binaries on macOS 27 are tagged for OS 27.0 while this app targets iOS 18.0; before shipping to devices older than iOS 27, either build those three libraries from source with a lower deployment target or raise the app's minimum iOS version.

## Hardest constraints

### 1. Building the core on a current Mac

- Upstream builds with GHC 9.6.3 and works around older macOS SDK transitions (`use-macos26-sdk.sh`). On Xcode 27.3, `make core` succeeds directly with the default SDK and `MACOSX_DEPLOYMENT_TARGET=15.0`.
- If a future Xcode breaks the Haskell build, install an older Xcode beside the current one and set `DEVELOPER_DIR` for `make core` only.
- The Simulator slice is arm64 only.

### 2. Push notifications

Instant notifications cannot work with an untouched core and our own bundle ID:

- Apple accepts a push only from the team that owns the bundle ID. Upstream's notification server signs with a team ID and an app topic (`chat.simplex.app`) that are constants in its source.
- The core has a fixed list of upstream's notification servers. We found no command or option that changes it.

| Option | Result | Cost |
| --- | --- | --- |
| Periodic refresh | iOS wakes the app when it chooses. Upstream asks for 20 minutes, and iOS often waits longer | No server, no core change |
| Own notification server | Instant | Two source changes (server constants and the core's server list), a public server to run, and an APNs key. Breaks the untouched-core rule |
| Configurable upstream | Instant, core still untouched | Upstream has to accept the change, and we still run a server |

`DeliveryMode` hides `instant` until a server exists. Start with periodic refresh and propose the change upstream.

Instant mode also needs a Notification Service Extension that runs a second copy of the core on the shared database. Upstream gives that copy a 512 KB starting heap (the app gets 64 MB) because extensions have little memory. The database then has to live in an App Group from the first release, or users will need a migration later.

Do not declare background modes before the feature that uses them ships. App Review rejects unused ones.

### 3. AGPL on the App Store

- AGPL section 10 forbids extra restrictions on people who receive the software. Apple's terms add some. The FSF holds that the two conflict, and VLC was removed from the App Store over the same question in 2011.
- SimpleX Chat Ltd can ship its own app because it owns the code or has contributor agreements. We only have the license, and it has no App Store exception.
- The clean fix is written permission from SimpleX Chat Ltd (`chat@simplex.chat`). Ask in the same message about compatibility wording. This is an engineering summary, not legal advice.

### 4. Upstream opts out of Liquid Glass

Upstream's Info.plist sets `UIDesignRequiresCompatibility`, so its views are not a base for this design. The shell is new code, and every screen (groups, files, calls, migration between devices) is ours to build and maintain. Calls also depend on WebRTC and CallKit, which are outside the core.

## Privacy rules

- `PrivacyGate` covers content as soon as the scene is not active, and drops decrypted content from memory in the background.
- With the lock on, returning after 30 seconds needs Face ID or the passcode. A failed scan never prompts again on its own.
- A load that finishes after a purge is discarded.
- `AlertContent` limits what message text reaches the system's notification store, outside the app's own memory.
- Swift cannot reliably wipe strings from memory. Purging releases them and no more.
- The cover is an overlay on the root view. A future sheet needs its own.

## Layout

| Posture | Usable size beside the Duo rail | Layout |
| --- | --- | --- |
| Folded portrait | 382 x 678 | List, thread pushed |
| Folded landscape | 594 x 466 | List, thread pushed |
| Unfolded portrait | 669 x 951 (no rail) | List, thread pushed |
| Unfolded landscape | 867 x 669 | List beside thread |

`LayoutMetrics` decides from the measured container. Height includes the safe area, so the keyboard never changes the posture. Folding with a thread open pushes that thread.

## Before the App Store

- [x] Final name and bundle ID without "SimpleX": Nordveil, `com.berserkresults.nordveil`. The bundle ID cannot change after the first upload. `make release-gate` rejects the old placeholders.
- [ ] Written permission from SimpleX Chat Ltd for App Store distribution.
- [ ] Original icon and artwork.
- [ ] Public source repository, linked in the app and the listing, with a tag for each build.
- [ ] "Unofficial" and "Compatible with SimpleX network" in the description. No upstream logo or screenshots.
- [ ] Encryption export answers. Upstream declares its use exempt (`ITSAppUsesNonExemptEncryption` is false). This repo leaves the key out, so you make that declaration yourself.
- [ ] Reporting, blocking, and contact details for user-generated content (guideline 1.2).
- [ ] Privacy policy and privacy manifest.
- [ ] Decide on `simplex:` links. Both apps can claim the scheme and iOS picks one. `https://simplex.chat` links open only upstream's app.
