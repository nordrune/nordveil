# Nordveil

Independent third-party iOS client compatible with the SimpleX network. It is unofficial and not affiliated with SimpleX Chat Ltd. It puts a new SwiftUI shell with Liquid Glass and iPhone Duo layouts on top of the unmodified upstream core.

**Status: scaffold.** The shell shows sample data in Debug builds. It does not send or receive messages yet, and nothing here has been built with Xcode.

## Start

On Linux or macOS:

```sh
make check        # static guard, lint, and package tests
make verify-pin   # confirm the upstream tag has not moved
```

On an Apple Silicon Mac with Xcode 27.2 and XcodeGen:

```sh
make build        # Simulator build without the core
make core         # build the pinned upstream core into Vendor/ (slow, needs GHC)
make build        # the same app with the core linked
```

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) lists the toolchain for `make core`.

## Layout

| Path | Contents |
| --- | --- |
| `UPSTREAM.json` | Upstream release, commit, file hashes, and how the core links |
| `CoreBridge/` | Session, transport protocol, and reply envelope. `Live/` is the only code that calls the core |
| `Packages/GlassShell/` | `GlassCore` (layout, privacy, and notification rules) and `GlassShell` (SwiftUI) |
| `Sources/App/` | App entry point |
| `Config/Base.xcconfig` | App name and bundle ID. Set your signing team in the gitignored `Config/Local.xcconfig` |

## License

AGPL-3.0-only. See [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md) for the upstream core, trademarks, and artwork.
