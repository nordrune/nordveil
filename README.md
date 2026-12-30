# Nordveil

Independent third-party iOS client compatible with the SimpleX network. It is unofficial and not affiliated with SimpleX Chat Ltd. It puts a new SwiftUI shell with Liquid Glass and iPhone Duo layouts on top of the unmodified upstream core.

**Status: early.** Direct chats, groups, contact requests, addresses, one-time links, incognito, several profiles, and server settings work on the real core. So do editing, reactions, forwarding, search, tags, public channels, notes to self, encrypted photos, videos, voice messages, and files, and backups. Notifications come only when iOS wakes the app now and then, and there are no calls yet. See [what is missing](docs/ARCHITECTURE.md#not-built-yet). It needs iOS 27.

## Start

On Linux or macOS. Linux needs [Nix](https://nixos.org/download/) with flakes enabled, which brings Swift and the linter:

```sh
make check        # static guard, lint, and package tests
make verify-pin   # confirm the upstream tag has not moved
```

On an Apple Silicon Mac with Xcode 27.3 and XcodeGen:

```sh
make build        # Simulator build without the core, on sample data
make core         # build the pinned upstream core into Vendor/ (slow, needs GHC)
make build        # the same app with the core linked
make device       # Release build on the paired iPhone
make ota          # signed build to an optional self-hosted OTA target
```

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) lists the toolchain for `make core`.

## Layout

| Path | Contents |
| --- | --- |
| `UPSTREAM.json` | Upstream release, commit, file hashes, and how the core links |
| `CoreBridge/` | Session, transport protocol, and reply envelope. `Live/` is the only code that calls the core |
| `Packages/GlassShell/` | `GlassCore` (state, core commands and replies, layout and privacy rules) and `GlassShell` (SwiftUI) |
| `Sources/App/` | Entry point, Keychain, storage, and core lifecycle |
| `Config/Base.xcconfig` | App name and bundle ID. Set your signing team, and your own bundle ID, in the gitignored `Config/Local.xcconfig` |

See [CONTRIBUTING.md](CONTRIBUTING.md) to change something, and [SECURITY.md](SECURITY.md) to report a vulnerability.

## License

AGPL-3.0-only. See [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md) for the upstream core, trademarks, and artwork.
