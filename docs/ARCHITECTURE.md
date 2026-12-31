# Architecture

## Boundaries

```
Sources/App            entry point, scene phase, Face ID, Keychain, storage, core lifecycle
  Packages/GlassShell  GlassShell (SwiftUI) on GlassCore (rules, commands, JSON readers)
    Sources/App/Calls  WebRTC, CallKit, and audio behind the ports of GlassCore
  Sources/Share        share extension on GlassCore alone, without the core
  CoreBridge           CoreSession, CoreTransport, CoreReply
    CoreBridge/Live    only caller of the C interface
      Vendor/UpstreamCore.xcframework   built from the pinned upstream commit
```

- `CoreBridge` sends command strings in and returns JSON bytes, parsing only the reply envelope.
- `GlassCore` has no UI imports so its test suite runs on Linux. `Wire/` encodes commands and decodes replies; `ChatClient` exposes typed calls; `ShellModel` holds active state.
- `GlassShell` and `CoreBridge` do not import each other; `Sources/App` wires them together.

## Key invariants

- **Untouched upstream core:** `UPSTREAM.json` pins upstream release `v7.1.10` (`3d1abbbb916dc742f3fec82fe2901d813be73a40`; internal core version `7.1.7.0`). No custom cryptography or protocol code lives in this repo.
- **Startup order:** `CoreStorage` opens `Nordveil` in the App Group container (excluded from backups, protected after first unlock). `DatabaseKeychain` reads or generates a 32-byte passphrase scoped to the App Group. Network settings from the encrypted database (defaulting to private routing) are applied before `/_start`; if they fail, the core does not connect.
- **Background lifecycle:** On suspend, `CoreActivity` drains submitted sends, runs `/_app suspend`, and calls `chat_close_store` before iOS suspends the process so open SQLite locks in the App Group cannot trigger `0xdead10cc`. Returning runs `chat_reopen_store` before `/_app activate`.
- **Atomic backup restore:** `ArchiveImport` unpacks and imports into a staged `Nordveil-import` directory using a separate core instance, verifies every SQLCipher page with `PRAGMA cipher_integrity_check`, re-keys to the device passphrase, and swaps with `renamex_np(RENAME_SWAP)` so failures leave the live store intact.
- **Moving to a new iPhone:** Two devices on one store break its ratchets, so at most one may run without being asked. `ChatClient.prepareMoveExport` stops the core and keeps it stopped. Until `eof` is sent the move can be undone; `MoveMark` is written into the store before that, and from then on `start` refuses, also after a relaunch, until the new iPhone sends `committed` or the owner answers. It sends that only when every attachment was copied and the chats have opened; a store that is in place but incomplete sends nothing, so neither side erases or resumes by itself. `RetiredStore` renames the store away before anything is deleted, so an interrupted erase never leaves a database without its passphrase and finishes at the next launch or before the next store opens. `MoveOut` holds the rules, `ShellModel+Move` runs both sides, and `NearbyMover` carries `MoveFrame`s over Bonjour and the system's TLS 1.2 with `ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256` (Network.framework completes no TLS 1.3 handshake with an external key and silently replaces suites it does not support, so the negotiated one is checked). The key exists only in the QR code.
- **Privacy boundary:** `PrivacyGate` shields inactive scenes and purges decrypted messages, decoded images, and search state in memory on backgrounding. Drafts stay (see below). Sent photos and videos are re-encoded from pixels without EXIF/GPS metadata (see Photos and Videos). `TemporaryExports` holds decrypted open/share copies under complete file protection and removes them on dismiss, purge, and launch. No remote link previews are fetched or rendered.
- **Photos:** `ImageStripper` makes every photo from the original in one step, so the picker hands over the current encoding and the core only makes the small preview, from the clean bytes. `ImageRule` holds both ladders. A standard photo ends at 261,120 bytes, upstream's limit, which with name, length, and seal fills one 256 KiB chunk of XFTP. It loses pixels before its JPEG quality falls below 0.66. A picture with transparency stays a PNG while that fits at 2048 pixels or more, and otherwise becomes a JPEG on white. A full-size photo keeps 4096 pixels and starts at 0.84. A still image sent as a file stays at 0.9 and 8192 pixels.
- **Videos:** `VideoPlan` picks at most 720p, 30 pictures a second, and 2 Mbit/s, never more than the original has, and less for a video that would pass the 1 GiB limit. `VideoReader` writes H.264 High and AAC in an MP4. A video composition turns the picture upright and maps HDR to BT.709.
- **Long voice messages:** Upstream caps one voice message at 300 seconds. `SystemRecorder` starts the next file 0.3 seconds before that, so no word is lost, and the full part goes to `ShellModel.voiceParts`. The last part is always `attachment`. Nothing leaves before the user sends, which queues one message for each part in order, with the text and the reply on the first. A recording ends after 6 parts.
- **Drafts:** The core has no command for drafts, so `ShellModel+Drafts` saves them through `DraftStore`. `DraftKeychain` keeps one item for this device only, readable while it is unlocked. It holds the unsent text of each chat, the ID of the message it answers, and the records of its attachment and of earlier voice parts, whose files stay encrypted in the core's folder. The reply is read from the core again, so nobody else's words are saved. Typing is saved twice a second at most, and at once when the scene turns inactive. A saved draft names its profile, and is dropped for any other. Sending, clearing or deleting the chat, leaving the group, a chat that closes, switching the profile, Lock now, and turning off Keep drafts delete it. A restore or an erasure empties the item before it touches the store, so an interruption leaves nothing for other chats, and a launch without a profile does the same because the Keychain outlives a deleted app.
- **Formatted text:** The core finds the formats, and `WireSegment` turns `formattedText` into the `MessageSpan`s of a message, without the marks. Hidden text is replaced with `MessageSpan.cover` in lists, quotes, and search labels, and is not in the view of a bubble before a tap uncovers it there. `MarkdownStyle` puts the marks around a selection from the edit menu of iOS and offers a style only when `MarkdownScanner` reads the result back as that style, so no spoiler is sent in the open.
- **Mentions:** The core takes `mentions` as names in the text without `@` and quotes, each with a `groupMemberId`. It refuses a whole message with more than three, or with a name that its parser does not find in the text. `MarkdownScanner` follows that parser and may miss a mention but must not invent one, and `Mentions.used` drops the rest before a send or an edit. A mention is written with the name everyone knows, never with the user's own alias. The members of a group are read when it opens, into `ShellModel.threadMembers`. Saved drafts keep the names and IDs of the members they mention.
- **Attachments:** `ShellModel.attachments` holds up to 10 in the order they are sent, each as a `StagedItem` that is being prepared or ready. `StagingLane` prepares two at a time. Sending queues one message for each, with the text and the reply on the first. HD is one switch for all photos, and a photo that fails in full size goes back alone. A voice message is always alone and makes way for media. `HeldDraft.others` keeps the ones after the first.
- **Photo and camera panel:** `MediaPanelLayout` sizes the panel over the composer from the room between the navigation bar and the keyboard. Without enough room, the system's picker or the full camera takes its place. `PhotoLibrary` is an actor and the only reader of PhotoKit; `RecentMedia` holds the grid and the marks, and drops both when the panel closes. `ShellModel.mediaPanel` says which one is open and `ShellRootView` keeps `RecentMedia`, because each posture builds its own composer; another chat, a search, and picking messages close the panel. `ComposerLayout` takes lines, and then the size of the attachments, from the composer when the keyboard and large text leave too little room. Without access, the system's picker opens instead, which needs none. The inline camera and the full one share `CaptureModel`, whose session ends when its view goes, a sheet covers it, a call starts, or the app leaves the screen. The panel is a card without glass, because the controls over its pictures have it.
- **Pasting:** The composer offers Paste from the pasteboard's type names alone (`PasteRule`) and reads the content only when the user pastes. `ShellModel.attachPaste` sends it down the same path as a picked photo, video, or file, and deletes the protected copy in the capture folder.
- **Sharing from other apps:** `NordveilShare` runs no core, because a second one on the same store breaks its ratchets, locks SQLite in the App Group, and does not fit into the 120 MB of an extension. It knows no chats either. `SharePlan` picks what to read from the types, and `PendingShareStore` keeps up to 10 files and the text in `PendingShare/<id>/` of the App Group, with complete protection and out of backups, and writes the manifest last. `nordveil://share/<id>` then opens the app. iOS has no supported way to do that from a share extension, so it goes through the responder chain, and `ShellModel.lookForShare` finds the share anyway when the user opens the app. `ShellModel+Share` waits for `PrivacyGate`, asks for the chat, moves the files to the captures, and puts them through the same staging as a pasted photo, video, or file. Links lose their trackers only when “Remove link tracking” is on. The folder goes with the sheet, on a purge, and at launch once it is 10 minutes old. A younger one may be on its way.
- **Forwarding to several chats:** `ShellModel.forward` sends one `/_forward` after the other, because the core encrypts and uploads the files again for each chat. `ForwardRun` holds the state of each, never sends to a chat twice, and keeps the failed ones for another try. A run counts as a pending send, so the core stays awake for it, and what a stopped core did not take is reported after the next load.
- **Swiping a message:** `MessageSwipeWays` gives the quick reaction the direction that replies leave free, so one recognizer serves both. The edge of the window and the wait of the system's back gesture concern only the one that moves like going back. `ReactionOptions` keeps the quick reaction and the order of the menu in `UserDefaults`, and never tells contacts.
- **Duo layout:** `LayoutMetrics` drives layout from measured container size (never size classes or screen bounds), placing chat list beside thread only in unfolded landscape (`867 x 669` beside rail). `SplitState` decides whether the list is full (220 to 440 points, with 400 left for the thread), a rail of avatars (80 points), or hidden, and where a drag snaps from one to the next. Only the chosen width, the rail, and whether the list is hidden go to `UserDefaults`. `AdaptiveSplitView` gives both panes their final size at once and animates only the edge that uncovers the list, so a pane is laid out once for each change and never for each frame. Keep `withAnimation` away from `ShellModel.split`.
- **Developer console:** `ChatClient.runRawCommand` sends typed text to the core and returns the reply unread, except that it follows a manual `/_stop` and `/_start`, because a stopped core must never be suspended. It refuses while a backup or a move runs. The log is part of `SheetContent`, so it goes with the sheet and with a purge.
- **Personal updater:** `Sources/App/PersonalUpdate.swift` exists only under `PERSONAL_OTA`, which `OTA_CONDITIONS` in the gitignored `Config/Local.xcconfig` turns on. One `PersonalUpdateChecker` looks for a newer build when the app comes to the front and when the settings open. It feeds the banner over the chats, which can be dismissed for each build, and the pill in the settings, which stays. `ShellRootView` takes both as plain views and knows nothing of updates. `make preflight` keeps the settings empty in tracked files, and `make testflight` clears them and checks the archive.
- **Calls:** `CallMachine` holds every rule of a one-to-one call as a pure reducer, and `CallCenter` carries out its effects through `CallEngine` (WebRTC), `CallSystem` (CallKit), and `CallBackend` (`/_call ...`). One lane keeps the commands of the core in order, and another the steps of the engine. Stopping the engine never waits for either.
- **Call encryption:** The core derives the media key and encrypts each frame (`chat_encrypt_media`, `chat_decrypt_media`). `MediaFrames` leaves only the first bytes readable that WebRTC's packetizer needs: 1 for audio, 10 for a VP8 key frame, and 3 for any other. So VP8 is the only video codec. A frame the core refuses is dropped, and a call with a key never starts without its cipher. Session data and keys never reach a log.
- **Call addresses:** `webrtcPolicyRelay` is on by default, which makes WebRTC use only relays. `CallCenter` also drops every other candidate before it is sent. A call does not start while the saved servers cannot be read or hide nothing. Settings live in the core's `AppSettings`, and only the on/off switch is in `UserDefaults`.
- **Calls in the background:** `CoreLifecycle` keeps the core awake while `CallCenter.needsCore`, and stops it when the call is over and its last command is sent. While a call has sound, iOS keeps the app running without a background task, so `willStopSound` takes a new one before the engine stops. Returning to the app must not send `/_app activate` then, because `restoreCalls` would replace the running call in the core. Without PushKit, which needs upstream's push server, calls ring only while the app runs, and the `voip` background mode stays out.
- **Notifications:** Instant APNs requires a notification server signed for this app's bundle ID, whereas the untouched core only talks to upstream's servers. Only periodic `BGAppRefreshTask` (`APP_REFRESH_TASK`, off by default) is enabled until upstream supports configurable notification servers.

## Core v7.1.10 quirks

Check these whenever the pin in `UPSTREAM.json` moves:

- `/_app suspend` on a stopped core makes the next `/_start` hang; `ChatClient.isRunning` guards against it.
- `/_save app settings` drops unknown fields and `/_get app settings` falls back silently on read errors; `ChatClient.editAppSettings` always merges against our private-routing defaults.
- A SOCKS proxy must be an IP address (`localhost` is rejected).
- `/_db export` requires a stopped core and an existing `assets/wallpapers` directory.
- `/_db import` overwrites the active store without verifying checksums; `ArchiveImport` isolates import and runs `PRAGMA cipher_integrity_check`.
- `/_update item` replaces `msgContent` if only text is sent (stripping video previews), so edits preserve the original content wrapper.
- `*text*` arrives as `bold` with `singleStar`, which upstream's apps show in italics. Bold is `**text**`.
- `/_call reject` is not sent to the caller, who keeps ringing. An app that calls rings for 180 seconds at most.
- The core keeps one call for each contact. When two contacts call each other at the same moment, each core replaces its own call with the other one, and neither can be answered. Calling again works.
- Reactions are a fixed list of eight: 👍 ❤ 😂 😢 😀 👎 🚀 ✅. `mrEmojiChar` in `Protocol.hs` and `knownReaction` in `Commands.hs` refuse every other emoji, and a heart with a variation selector. `Reaction.choices` has the same eight, and a picker for others would only offer failures. Last verified: 2026-12-31, at `v7.1.10` (core `7.1.7.0`). Check again when `UPSTREAM.json` moves. `.upgrade-holds.json` has the hold, and `make preflight` compares its release with the pin.
- `/_forward` silently drops attachments missing from local disk; `CoreHost.hasFiles` checks before offering forward.

## Build the core

Upstream does not publish prebuilt iOS binaries for stable release tags, so `make core` (`scripts/sync-upstream-core.sh build`) compiles the pinned commit on Apple Silicon, verifies `UPSTREAM.json` hashes before and after, builds upstream's C/ObjC shims, and packages `Vendor/UpstreamCore.xcframework` with `Vendor/PROVENANCE.txt`.

Toolchain setup on Apple Silicon macOS (Xcode 27.3):

```sh
brew install ghcup xcodegen openssl@3 libffi gmp autoconf automake make
ghcup install ghc 9.6.3 && ghcup set ghc 9.6.3
ghcup install cabal 3.10.2.0 && ghcup set cabal 3.10.2.0
cabal update
```

Stock GHC reserves 256 GiB of virtual address space (`USE_LARGE_ADDRESS_SPACE`), which crashes at launch on a physical iPhone. Compile GHC 9.6.3 once with `--disable-large-address-space` (with `alex` and `happy` on `PATH` and GHC's upstream fix for `#23385`):

```sh
SDK="$(xcrun --sdk macosx --show-sdk-path)"
ghcup compile ghc -v 9.6.3 -b 9.6.3 --hadrian -f perf --docs none \
  --patch https://gitlab.haskell.org/ghc/ghc/-/commit/593c211b55a9d2b51662a0ec6c6b639423a7afcf.patch \
  -o 9.6.3-ios -- \
  --disable-large-address-space --with-system-libffi \
  --with-ffi-includes="$SDK/usr/include/ffi" --with-ffi-libraries="$SDK/usr/lib" \
  --with-intree-gmp ac_cv_prog_cc_c23=
ghcup set ghc 9.6.3-ios
```

`ac_cv_prog_cc_c23=` prevents autoconf 2.72 from appending `-std=gnu23` to `CC` during bindist install. If the bindist builds in `~/.ghcup/cache/` and fails only on install, run `ghcup install ghc -u "file://$HOME/.ghcup/cache/ghc-9.6.3-*.tar.xz" --set 9.6.3-ios -- ac_cv_prog_cc_c23=`.

`make gen` links `Vendor/UpstreamCore.xcframework` automatically when present (keeping `-dead_strip` enabled) and falls back to sample data otherwise. `make device` refuses a core built with a large-address-space GHC runtime.
