# Notice

Nordveil is an independent third-party iOS client compatible with the SimpleX network. It is unofficial. It is not made, endorsed, or supported by SimpleX Chat Ltd.

## Upstream core

- The Haskell core comes from [simplex-chat/simplex-chat](https://github.com/simplex-chat/simplex-chat), copyright SimpleX Chat Ltd and contributors, under AGPL-3.0.
- [UPSTREAM.json](UPSTREAM.json) pins the exact release and commit. The core is built from that commit without changes. This repository contains no core source, no patches to it, and no cryptography or protocol code of its own.
- `scripts/sync-upstream-core.sh` packs upstream's C header and its two small C and Objective-C shims with the core, also unchanged.

## This shell

- Copyright (C) 2026 Nordveil contributors.
- The SwiftUI shell, the bridge, and the scripts are a separate work, written with AI assistance, and licensed under AGPL-3.0-only. See [LICENSE](LICENSE).
- Anyone who receives a build is entitled to the complete corresponding source: this repository at the build's commit plus the pinned upstream commit.

## Trademarks and artwork

- SimpleX, SimpleX Chat, and their logos are trademarks of SimpleX Chat Ltd. Their [trademark policy](https://github.com/simplex-chat/simplex-chat/blob/v7.1.10/docs/TRADEMARK.md) does not allow them in the name, branding, or logo of other software, including forks. This project uses the name only to state compatibility.
- Upstream's icons, illustrations, and screenshots are proprietary under its [asset license](https://github.com/simplex-chat/simplex-chat/blob/v7.1.10/assets/ASSETS_LICENSE.md). None of them are included here.
