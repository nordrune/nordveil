# Notice

Nordveil is an unofficial third-party iOS client compatible with the SimpleX network. It is not made, endorsed, or supported by SimpleX Chat Ltd.

## Upstream core

- The Haskell core comes from [simplex-chat/simplex-chat](https://github.com/simplex-chat/simplex-chat), copyright SimpleX Chat Ltd and contributors, under AGPL-3.0.
- [UPSTREAM.json](UPSTREAM.json) pins the exact release and commit. The core is built from that commit without changes. This repository contains no core source, no patches to it, and no cryptography or protocol code of its own.
- `scripts/sync-upstream-core.sh` packs upstream's C header and its two small C and Objective-C shims with the core, also unchanged.

## WebRTC

- Calls use the WebRTC framework from [simplex-chat/WebRTC](https://github.com/simplex-chat/WebRTC), a build of Google's WebRTC with a frame encryption API, under the BSD license of the WebRTC project authors. `UPSTREAM.json` pins its revision. Xcode downloads it, and this repository does not contain it.
- `Sources/App/Calls/WebRTCCallEngine.swift` and `FrameCrypto.swift` follow the call setup of upstream's iOS app, copyright SimpleX Chat, under AGPL-3.0.

## This shell

- Copyright (C) 2026 Nordveil contributors.
- The SwiftUI shell, the bridge, and the scripts are a separate work, written with AI assistance, and licensed under AGPL-3.0-only. See [LICENSE](LICENSE).
- Anyone who receives a build is entitled to the complete corresponding source: this repository at the build's commit plus the pinned upstream commit.

## Trademarks and artwork

- SimpleX, SimpleX Chat, and their logos are trademarks of SimpleX Chat Ltd. Their [trademark policy](https://github.com/simplex-chat/simplex-chat/blob/v7.1.10/docs/TRADEMARK.md) does not allow them in the name, branding, or logo of other software, including forks. This project uses the name only to state compatibility.
- Upstream's icons, illustrations, and screenshots are proprietary under its [asset license](https://github.com/simplex-chat/simplex-chat/blob/v7.1.10/assets/ASSETS_LICENSE.md). None of them are included here.
