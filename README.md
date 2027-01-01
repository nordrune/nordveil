# Nordveil

Unofficial third-party iOS client compatible with the SimpleX network. Not affiliated with, endorsed, or supported by SimpleX Chat Ltd.

Nordveil pairs a native SwiftUI shell (Liquid Glass, iPhone Duo layouts, iOS 27+) with the unmodified upstream SimpleX Haskell core.

## Status

Early software. Core messaging works on the pinned upstream core: direct chats, groups, contact requests, addresses, one-time links, incognito, multiple profiles, server and network settings, editing, reactions, formatted text, mentions, forwarding to several chats, sharing from other apps, search, tags, public channels, notes to self, encrypted photos/videos/voice messages/files, one-to-one voice and video calls, encrypted backups, and moving to a new iPhone over the local network.

Reactions are limited to 👍 ❤ 😂 😢 😀 👎 🚀 ✅. The upstream core refuses every other emoji, so there is no picker for more. The ones you used last come first, and a swipe gives the one you choose in **Settings > Chat preferences**.

Not built yet:
- Instant push notifications (background refresh wakes periodically when enabled), so calls only ring while the app is open
- Custom database passphrase UI
- Hidden profiles and group member verification
- Channel relay management and server terms onboarding

## Privacy

- No accounts, analytics, or telemetry. See the [privacy policy](PRIVACY.md).
- Local SQLCipher database and Keychain passphrase stay in the App Group container, excluded from backups.
- No remote link previews; an optional setting strips trackers from links, and EXIF/location metadata is stripped from sent photos and videos.

## Build and check

On Linux or macOS (Linux uses Nix with flakes for Swift and `swift-format`):

```sh
make check        # static guards, lint, and Swift package tests, plus the Simulator build on macOS
make verify-pin   # confirm the upstream tag still points at the pinned commit
```

On an Apple Silicon Mac with Xcode 27.3 and XcodeGen:

```sh
make build        # Simulator build without the core (sample data)
make core         # build the pinned upstream core into Vendor/ (needs GHC 9.6.3)
make build        # Simulator build linked with the core
make device       # Release build on a paired iPhone
```

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the `make core` toolchain setup and architectural invariants.

## Layout

| Path | Contents |
| --- | --- |
| `UPSTREAM.json` | Pinned upstream release, commit, file hashes, and link metadata |
| `PARITY.json` | Upstream iOS features at the pin: done, omitted with a reason, or todo |
| `CoreBridge/` | Session and transport protocol; `Live/` is the only caller of the C FFI |
| `Packages/GlassShell/` | `GlassCore` (state, wire protocol, rules, tests) and `GlassShell` (SwiftUI) |
| `Sources/Share/` | Share extension: copies what other apps share into the App Group, without the core |
| `Sources/App/` | Entry point, Keychain, storage, privacy manifest, and core lifecycle |
| `Config/Base.xcconfig` | App identity; override team and bundle ID in gitignored `Config/Local.xcconfig` |

See [CONTRIBUTING.md](CONTRIBUTING.md) and [SECURITY.md](SECURITY.md).

## License

AGPL-3.0-only. See [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md).
