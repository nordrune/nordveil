# Architecture

## Boundaries

```
Sources/App            entry point, scene phase, Face ID, Keychain, storage, core lifecycle
  Packages/GlassShell  GlassShell (SwiftUI) on GlassCore (rules, commands, JSON readers)
  CoreBridge           CoreSession, CoreTransport, CoreReply
    CoreBridge/Live    the only caller of the C interface
      Vendor/UpstreamCore.xcframework   built from the pinned upstream commit
```

- **CoreBridge** passes command strings in and JSON bytes out. It reads only the envelope (`result` or `error`, and the tag). It holds no keys beyond passing the database passphrase to the core.
- **GlassCore** has no UI imports, so its tests run on Linux. `Wire/` builds every command and reads every reply. `ChatClient` turns those into typed calls, and `ShellModel` holds the state.
- **GlassShell** and **CoreBridge** do not know about each other. The app connects them.

## Talk to the core

- Command strings live in `WireCommand`. The grammar is `chatCommandP` in the pinned `src/Simplex/Chat/Library/Commands.hs`.
- Replies are read into `Conversation` and `Message` at once. Readers name only the fields they use, and one unreadable item never hides the rest of a chat.
- `Tests/GlassCoreTests/Fixtures` holds JSON recorded from the pinned core. Record it again when the pin moves.
- `CoreHost` owns the session and runs the only event loop. Events reach `ShellModel` through one stream.
- Replies and events reach `ShellModel` on two ways, so messages can come out of order. `ChatThread` keeps them sorted by the time they were sent and then by ID, and a late one never replaces a newer last message in the chat list.
- The core reports on all profiles at once. `CoreEvent` carries the profile, and `ShellModel` drops events of the ones that are not active.
- An edited record (profile, group profile, preferences, servers, network) goes back as the JSON that came, with only the known fields changed. `JSONValue` holds it, so fields of a newer core survive.
- The core reports errors with whole contacts and groups inside. `ChatFailure` keeps only the case names.

### What the pinned core does that its grammar does not show

Found by running v7.1.10. Check these again when the pin moves.

- `/u` keeps answering with the old receipt and auto-accept settings after a change. `/users` reads the database.
- `/network` reads the network settings and `/_network <json>` sets them. The core forgets them when the app ends (see step 4 below). Its own defaults never route privately, and use onion hosts as soon as there is a proxy (`onionViaSocks`), so this app never runs on them.
- `/_get app settings` falls back to its defaults without an error, field by field, when it cannot read what was saved. After a pin move, check that a saved proxy still comes back before changing any setting, because the next save makes the defaults permanent.
- `/_save app settings` replaces the whole record and drops fields the core does not know. See [App settings](#app-settings).
- A SOCKS proxy must be an IP address. `localhost` is refused.
- Only an owner can change a group's name or preferences (`/_group_profile`). An admin cannot.
- An address made by this core shows the profile in its link, so accepting a request to it incognito is always refused, by hand and automatically. An incognito one-time link works.
- `/_create member contact` only makes the chat. `/_invite member contact` tells the member, and `/_create` works once for each member. `Conversation.Status.unsentInvite` is the state in between.
- `/_db export` needs a stopped core and an `assets/wallpapers` folder.
- `/_app suspend` on a stopped core makes the next `/_start` hang forever. `ChatClient.isRunning` prevents that.
- The active profile can be deleted only when it is the last one. The core then has to be stopped, like in upstream's app.

- `/_reaction` takes one character of `👍👎😀😂😢❤🚀✅`, with no variation selector after the heart, and at most three from one person on one message. Anything else is a parse error. `Reaction.choices` holds the list.
- Notes (`*<id>`) refuse reactions, replies, chat settings, and `/_delete`. `/_clear chat` empties them.
- `/_read chat` leaves the user's own unread mark. `/_unread chat <ref> off` clears it.
- `/_update item` with the same text answers `chatItemNotChanged`. A forwarded message is never `editable`.
- `/_forward` drops a file that is not on this device and still reports success, or sends nothing when there is no caption either. `MessageActions` offers forwarding only with the file.
- `/_get item info` reports delivery for each member. The protocol has no read receipts.
- `/_ttl <user> <seconds>` and `/_ttl <user> <chat> <seconds|default>` take no `off`. Zero keeps messages forever, and `default` follows the profile. A shorter time deletes older messages before the command answers and sends no event, so the open chat is read again. Notes accept the command and ignore it.
- `/_get chat … search=` ignores case for unaccented Latin letters only, and `%` and `_` are wildcards.
- Tags are for contacts and groups, never for notes. A second tag with the same name or emoji is refused with a database error, so `ChatTag.Draft` checks first. `/_tags <chat>` without IDs removes all.
- `/_public group` answers before any relay is active, and nobody can join until one is. A relay that fails later sends no event, so `/_get relays` is read again until all have settled. If a relay refuses at once, the core deletes the channel again.
- The owner of a channel posts with `#<id>(as_group=on)`. The link of a channel cannot be changed or deleted.
- After its file was deleted from this device, a message still reports it as complete. `/_forward` would then send it without the file, so `CoreHost.hasFiles` is asked first.
- `/_update item` takes a new kind of content as well as new text. A video that is edited as plain text loses its picture for everyone, without an error. `Message.content` therefore keeps the recorded `msgContent`, and an edit changes only its `text`. An empty caption is fine.
- The core lets the text of a voice message be edited. Upstream's apps do not offer that, and neither does this one.
- A voice message where it is not allowed is a `commandError` (`feature not allowed Voice messages`). Voice has its own preference, and the one for files does not matter for it. Notes take voice messages and videos.
- `/_db import` overwrites the store it is sent to before it looks at the archive, and never checks a passphrase. Afterwards that core does not start again, so a new one has to open the store.
- `/_db import` reports success for an archive with damaged bytes, and the database then opens. `/_db encryption` reports success for such a database too. Only `/sql chat PRAGMA cipher_integrity_check` (and `/sql agent …`) finds the bad page.
- `/_db encryption` with the same old and new passphrase does nothing, so it proves nothing about the database.
- After `chat_reopen_store` and `/_app activate`, `/_start` answers `chatRunning`, and what was sent meanwhile arrives within a second when the servers answer.
- A cancelled download goes back to `rcvInvitation` and keeps its `fileSource`, so only the status says whether a file is here. The first `rcvFileStart` reports 0 of 1. An invitation that arrives after the tap does not undo a running download. Only the answer to `/fcancel` and `rcvAborted` do (`MessageFile.isOfferedAgain`).

### Photos and files

The core encrypts every attachment with its own key, and this app only passes names, keys, and bytes. Those functions are not commands but C functions, so they go through `CoreTransport` like the rest.

- **Send a photo:** the bytes of the picker or the camera stay in memory and go to the core as they are. `chat_resize_image` turns them upright (Exif) and makes a JPEG or PNG of at most 255 KB and `chat_resize_image_uri` the preview inside the message. Both start from the pixels, so location and camera data are gone. `chat_write_file` encrypts the photo into the core's `files` folder.
- **Send a photo in full size (HD):** off for every new photo, and chosen in the composer. `ImageStripper` makes the picture again from its pixels, at most 4096 pixels a side (upstream's Android app and the core refuse more than 4320) and 18 MB. PNG stays PNG while it fits, and anything transparent becomes PNG. `ChatClient.stageFullPhoto` encrypts these bytes and lets the core make only the preview. To the other side it is an ordinary photo message, but above 510 KB upstream's apps do not download it on their own. `PhotoSource` keeps the original in memory until the photo leaves the composer, and changing the size deletes the file encrypted before. If the full size fails there, the composer goes back to the small one.
- **Send a file:** `chat_encrypt_file` reads the picked file and writes the encrypted one. The limit is 1 GB. A still image is written again first, upright and without Exif, GPS, or maker records (JPEG or PNG, at most 8192 pixels a side), into a capture file that is deleted right after encryption. It keeps the stem of its name. An image that cannot be read is refused, because it could hold a place. PDF, SVG, animations, and files with several pictures go as they are, with their metadata (`ImageRule.needsCleaning`).
- **Names:** photos, recordings, and videos get random ones (`IMG_`, `voice_`, `video_`, and 12 hex digits). Upstream puts the time in them.
- **Send a voice message:** `AVAudioRecorder` writes AAC in an `.m4a` (16 kHz, mono, 32 kbit/s, at most 5 minutes, like upstream) into a capture folder. `chat_encrypt_file` encrypts it as soon as the recording stops, and the raw file is deleted whether that worked or not. A phone call ends the recording and keeps it.
- **Send a video:** the picked movie is copied into a capture folder, and the camera writes there itself. It is exported as a 640x480 MP4 without location and camera data (`AVMetadataItemFilter.forSharing`). Its first picture becomes the preview, like that of a photo. Both raw files are deleted after encryption. A recorded one stays while its message can still be tried again.
- **Capture folders** are in `tmp/capture` with complete protection. A purge and the next launch empty them, together with everything the system's pickers left in `tmp`. A purge leaves them while a submitted message still needs its original, and they go right after it.
- **Camera:** `CaptureModel` runs our own `AVCaptureSession`. A photo closes the camera as soon as it is exposed, and a video when the recording stops. There is no question afterwards, because both wait in the composer. For a photo the audio session is not touched, so music plays on. Only the video mode takes the microphone. Leaving the app throws a recording away.
- **Before sending**, `ShellModel.staging` is the job that encrypts, and then `ShellModel.attachment` holds the encrypted file. Removing it, leaving the chat, or a purge ends the job and deletes the file. Sending hands either of them to `outgoing`.
- **Look at a draft:** a tap on its picture opens the same full-screen viewers as for a message. A photo comes from the bytes in `PhotoSource`, so it shows before it is encrypted and nothing is written. It cannot be shared from there, because the original can still hold a place. A video plays from `TemporaryExports` once it is encrypted. The viewer closes when the draft is removed or sent, or its chat closes (`ShellModel.closeDraft`).
- **Receive:** nothing is downloaded on its own, unless the user turns that on. Then small photos and voice messages (up to 510 KB) and videos (up to 1 MB) do, which are upstream's limits. That never approves a server: a file on unknown servers waits for a tap. The preview shows first, a tap sends `/freceive`, and another one `/fcancel`. A tapped voice message plays as soon as it is here, unless the user did something else meanwhile (`ShellModel.pendingVoicePlay`). When the file is on servers the user never chose and nothing hides the IP address, the core refuses with `fileNotApproved` and the app asks.
- **Delete all files:** empties the core's `files` folder for all profiles and never touches the database. The folder itself stays.
- **Profile pictures:** cropped to a square, and made again by the core from the pixels like a photo (`chat_resize_image_uri`, 12,500 characters). `ShellModel` keeps at most 120 decoded ones.
- **Look at a photo:** `chat_read_file` decrypts into memory, and nothing is written. `ShellModel` keeps the decoded pictures, at most 60 and only of the open chat. A photo above 20 MB opens as a file.
- **Play a voice message:** `chat_read_file` decrypts it into memory, and nothing is written. `SoundReader` decodes it from there one second at a time, and an `AVAudioEngine` plays it at 1x, 1.5x, 2x, or 2.5x with the same pitch (`AVAudioPlayer` ends at 2x). The speed stays for all voice messages until the app ends. There is one player. Closing the chat, a purge, another voice message, a recording, or a video stops it and drops the sound. Pulling out the headphones pauses it.
- **Play a video:** the viewer plays a copy from `TemporaryExports`, like an opened file. References to other files or servers inside the movie are never followed, and there is no picture in picture.
- **Files of other apps:** a restored backup can hold files that were never encrypted (`fileSource` without `cryptoArgs`). They are read as they are.
- **Open or share a file:** `chat_decrypt_file` writes a copy for the viewer and other apps. `TemporaryExports` gives each a folder in `tmp/export` with complete protection, and deletes it when the sheet closes, on a purge, and at launch. One that is still being written is deleted as soon as it is done. The viewer shows only kinds that cannot load anything from a server (`FileName.hasSafePreview`). The others can be shared.

### Sending

`ShellModel.submit` moves the text, the reply, and the attachment into `ShellModel.outgoing` and empties the composer at once, also while the attachment is still being encrypted. `OutgoingRow` shows the message until the core has taken it.

- Each chat sends in order, and chats do not wait for each other. A message that failed lets the next one pass.
- A failed message stays with its reason, and can be tried again or removed. Removing it deletes its file. Locking by hand, deleting the chat, and changing the profile remove failed messages too.
- Closing the chat or a purge does not touch submitted messages. Their text stays in memory until the core has them, and the decoded picture goes.
- Work that fails while the app is away (iOS can stop the encoder, and locks protected files with the phone) starts again after the next load. A `/_send` that failed never repeats on its own, because it could arrive twice.
- The core sends as the active profile, so changing the profile, an export, and an import first wait for what is on its way.

### App settings

The core keeps one `AppSettings` record for all profiles in its encrypted database. The network settings and the privacy options are both in it.

- `ChatClient.editAppSettings` reads the record, changes the known fields, and saves all of it. Edits of one record wait for each other (`inTurn`), also for profiles and groups. Fields that only other apps use survive.
- Every read passes our own network defaults. Without them, saving a privacy option would make the core's network defaults permanent, and those never route privately.
- The options are read before the first chat is shown. If that fails, the shell shows the error and no chats.
- Upstream's app downloads small photos by default, and this app does not.
- Upstream keeps "Show message status" in `UserDefaults`, and `AppSettings` has no field for it, so this app does the same.

### Startup and background

1. `CoreStorage` creates `Nordveil` in the App Group container: readable after first unlock, excluded from backups. See [Storage](#storage).
2. `DatabaseKeychain` reads the passphrase, or creates 32 random bytes on first launch. A database without its passphrase is an error, never a reason to make a new one.
3. The store opens with `yesUp`, so newer cores migrate it forward.
4. File folders and file encryption are set, then `/u` finds the profile. The network settings are applied next, and `/_start` connects last. Without a profile the shell shows onboarding.
   - Until the user saves other settings, these are the defaults of upstream's app (`NetworkConfig.reset`): private routing always, sending directly only when the IP address is hidden, and public hosts.
   - The settings are saved in the core's encrypted database (`/_save app settings`), because they can hold proxy credentials.
   - If they cannot be applied, the core does not start. Connecting without the user's proxy would show their IP address.
5. In the background, `CoreActivity.suspend` first waits until the core has taken every submitted message (`OutgoingQueue.drainOutgoing`). Then `/_app suspend` gives sends 15 seconds to finish, and then `chat_close_store` closes both databases. Without a profile there is nothing to suspend, but an open store is still closed.
6. If iOS ends the background time first, grants none, or terminates the app, `/_app suspend 0` stops the core at once and the store closes right after. Nothing waits for messages then. The ones the core does not have yet go out after the next load.
7. On return, `chat_reopen_store` runs before `/_app activate`, and the reload (`/u`, `/_start`, the chat list) waits for both. If the store does not reopen, the shell shows the error, and its retry repeats both steps.

### Storage

The database and its passphrase are shared through one App Group from the first install, so a Notification Service Extension can be added without a migration.

- `APP_GROUP_IDENTIFIER` in `Config/Base.xcconfig` feeds the entitlement and the `AppGroupIdentifier` Info.plist key. An extension needs the same two entries.
- The App Group ID is also the Keychain access group. iOS allows that without a team prefix or a `keychain-access-groups` entitlement. The query must name the group, because an App Group is never the default one.
- A device build without its App Group stops with an error. Only a Simulator build without entitlements falls back to `Application Support/Nordveil`, and it logs a warning.
- `make build` signs ad hoc, so the App Group and the Keychain work in the Simulator. With `CODE_SIGNING_ALLOWED=NO` there is no Keychain at all (`-34018`), so the app runs but the core cannot open a database.
- A database left in the fallback folder stops a build that has the App Group. `StoreLocation` holds these rules.
- iOS ends an app that is suspended while it holds a file lock in a shared container (`0xdead10cc`). `/_app suspend` alone does not prevent that, because the core's cleanup and late commands still write to the chat database. So the app stays awake until the store is closed.
- Closing the store keeps the controller, its events, and the key (`keepKey`), so the event loop runs on and reopening needs no Keychain. `CoreSession` refuses commands until then and runs store calls one at a time, because the core does not guard against two at once.

### Restoring a backup

The core's import destroys the store it runs in, so it never runs in the live one. `ArchiveImport` has the steps, `StagedStore` the folders, and `CoreHost` the second core.

1. The archive is read through `NSFileCoordinator` and copied into `Nordveil-import`, beside the live store. A file that cannot be read or is no ZIP ends it here.
2. The live core stops (`/_app suspend 0`) and closes its store. Nothing writes to it from now on.
3. A second core opens an empty store in `Nordveil-import/store` and imports the archive there.
4. A new core opens the result with the passphrase of the backup. Every page of both databases is checked, and only then is the passphrase changed to the one of this device.
5. A third core opens it with that passphrase, checks the structure, and looks for a profile.
6. The old core is dropped, and `renamex_np(RENAME_SWAP)` exchanges the two folders in one step. The live place holds a complete store at every moment.
7. The new store opens in its place, and only then is the old one deleted. If it does not open, the folders are exchanged back.

- Any failure before step 6 reopens the old store, and the chats go on as if nothing had happened.
- The Keychain does not change. Replacing its passphrase could not happen in the same step as the folders, and ending the app in between would lock the user out.
- Leaving the app gives up, because no database may stay open in the background. The screen stays on meanwhile, so the phone does not lock itself.
- What was unpacked is deleted at the end, on every failure, and at launch. A staged store that is left over goes when the live one has opened.
- With a profile on this device, the user confirms the loss and then Face ID or the passcode. On the first screen there is nothing to lose.
- The network settings are part of the backup, and the screen says so.
- `MigrationGuideScreen` names the buttons of the official app as of v7.1.10. Compare them with `DatabaseView.swift` when the pin moves.
- A damaged attachment is not found here. It fails when someone opens it, because each file has its own signature.

### Background refresh

`UIBackgroundModes` has `fetch`, and `BGTaskSchedulerPermittedIdentifiers` the one task (`APP_REFRESH_TASK`). It is requested when the app goes to the background and at the start of each round, never sooner than 20 minutes.

- `BackgroundRefresh` opens the store, wakes and starts the core, and listens until nothing has come for 6 seconds, at most 15. Then the notifications go out, `/_app suspend 0` stops the core, the store closes, and only then does iOS hear that the task is done.
- The expiration handler does the same, and blocks until the store is closed.
- Opening the app during a round keeps the core running. The round ends without notifications, and the shell reads the chats.
- During a round `EventRouter` keeps the events away from the shell. Otherwise decrypted messages would wait in its queue.
- The Simulator has no scheduler. On a phone, pause in the debugger and call `_simulateLaunchForTaskWithIdentifier:`.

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

1. Checks for an Apple Silicon Mac with the exact GHC and cabal versions in the pin, and for a GHC runtime with a small address space.
2. Fetches only the pinned tag and stops if it no longer resolves to the pinned commit.
3. Stops if the checkout has any local change, or if a file listed under `sha256` differs.
4. Runs upstream's own `build-core.sh` and `prepare-libs.sh`, with a private home directory so your Downloads folder stays untouched.
5. Checks again that the source is unchanged.
6. Compiles upstream's two shims, merges the archives, stops if the runtime inside still has a large address space, and creates `Vendor/UpstreamCore.xcframework`.
7. Writes `Vendor/PROVENANCE.txt` with the commit, tool versions, and hashes.

Setup on the Mac:

```sh
brew install ghcup xcodegen openssl@3 libffi gmp
ghcup install ghc 9.6.3 && ghcup set ghc 9.6.3
ghcup install cabal 3.10.2.0 && ghcup set cabal 3.10.2.0
cabal update
```

The stock GHC only bootstraps the one that builds the core. By default the GHC runtime reserves 256 GiB of address space at launch (`USE_LARGE_ADDRESS_SPACE`). macOS and the Simulator allow it, but a physical iPhone refuses, and the app exits in `hs_init_ghc` before any Swift runs. Upstream's Nix build sets `smallAddressSpace` for the same reason, so build GHC 9.6.3 again without the reservation:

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

- This needs `autoconf`, `automake`, `gnumake`, `alex`, and `happy` on the `PATH`. Homebrew has no `alex` or `happy`.
- `ac_cv_prog_cc_c23=` stops autoconf 2.72 from appending `-std=gnu23` to `CC`, which breaks the bindist `./configure` C++ check (it quotes `"$CC"`). If `compile` finishes the bindist tarball in `~/.ghcup/cache/` and fails only on install, install the cached archive directly with `ghcup install ghc -u "file://$HOME/.ghcup/cache/ghc-9.6.3-*.tar.xz" --set 9.6.3-ios -- ac_cv_prog_cc_c23=`.
- The patch is GHC's own fix for [#23385](https://gitlab.haskell.org/ghc/ghc/-/issues/23385). Without it, 9.6.3 does not compile with `--disable-large-address-space`. It moves `ACQUIRE_ALLOC_BLOCK_SPIN_LOCK` from `Storage.h` to `HeapAlloc.h`.
- The flag and the patch change the compiler on the Mac. The core source stays untouched.
- `make device` and `make ota` check the library in `Vendor/` again before they build, so an old core from the stock GHC stops them. `SKIP_BUILD=1` uploads the last export without this check.

`make gen` links the core when `Vendor/` has it. Without it, `UpstreamCore.isLinked` is false, and the app still builds and shows sample data. Only call `UpstreamCore.transport()` when the core is linked.

**Verified on Apple Silicon:** v7.1.10 builds cleanly on Xcode 27.3 with the default SDK (no `SDKROOT` override or SDK symlink needed), packs `Vendor/UpstreamCore.xcframework` for device and Simulator, links into Debug and Release builds, and initializes an encrypted SQLite/SQLCipher core database in the Simulator. Keep dead-code stripping enabled (`-dead_strip`), as Apple's linker crashes on the full archive without it.

**Limits of reproducibility:** upstream's source and Haskell dependencies are fixed by commit and by `cabal.project`. Homebrew's `libffi`, `gmp`, and `openssl@3` are not, so two builds can differ. Compare `PROVENANCE.txt` between them. Homebrew binaries on macOS 27 are tagged for OS 27.0, which matches the app's minimum of iOS 27.0. Supporting an older iOS would mean building those three libraries from source.

## Hardest constraints

### 1. Building the core on a current Mac

- Upstream builds with GHC 9.6.3 and works around older macOS SDK transitions (`use-macos26-sdk.sh`). On Xcode 27.3, `make core` succeeds directly with the default SDK and `MACOSX_DEPLOYMENT_TARGET=15.0`.
- The stock GHC 9.6.3 builds a core that runs in the Simulator and crashes at launch on a physical iPhone. It has to be compiled with a small address space first (see [Build the core](#build-the-core)).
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

`DeliveryMode` hides `instant` until a server exists. Periodic refresh is built (see [Background refresh](#background-refresh)) and off by default. The next step is to propose the change upstream.

Instant mode also needs a Notification Service Extension that runs a second copy of the core on the shared database. Upstream gives that copy a 512 KB starting heap (the app gets 64 MB) because extensions have little memory. The database and its passphrase already live in an App Group for this (see [Storage](#storage)). The app and the extension still need a handover, so that only one core uses the database at a time.

Do not declare background modes before the feature that uses them ships. App Review rejects unused ones.

### 3. AGPL on the App Store

- AGPL section 10 forbids extra restrictions on people who receive the software. Apple's terms add some. The FSF holds that the two conflict, and VLC was removed from the App Store over the same question in 2011.
- SimpleX Chat Ltd can ship its own app because it owns the code or has contributor agreements. We only have the license, and it has no App Store exception.
- The clean fix is written permission from SimpleX Chat Ltd (`chat@simplex.chat`). Ask in the same message about compatibility wording. This is an engineering summary, not legal advice.

### 4. Upstream opts out of Liquid Glass

Upstream's Info.plist sets `UIDesignRequiresCompatibility`, so its views are not a base for this design. The shell is new code, and every screen (groups, files, calls, migration between devices) is ours to build and maintain. Calls also depend on WebRTC and CallKit, which are outside the core.

## Privacy rules

- `PrivacyGate` covers content as soon as the scene is not active, and drops decrypted content from memory in the background.
- With the lock on, returning after the chosen delay (30 seconds by default) needs Face ID or the passcode. A failed scan never prompts again on its own.
- `UserDefaults` holds six settings and nothing else: the lock, its delay in seconds, incognito by default, whether messages show their status, whether notifications are on, and what they show.
- Switching or deleting a profile drops its chats and every late answer, like a purge. It also drops unsent drafts and failed messages, which a purge keeps.
- Closing or changing a sheet outdates what it was still reading (`sheetGeneration`). A change it already sent still reaches the chat list.
- A backup needs Face ID or the passcode each time. The core writes it to the temporary folder, encrypted with the database passphrase from the Keychain, which the shell shows beside it. The file is deleted when the screen closes, on a purge, and at launch. Leaving while the prompt or the export is still running abandons it, and the finished file is deleted at once.
- A load that finishes after a purge is discarded. Events that arrive while content is purged are dropped, because the core has them on disk.
- With previews off, a chat row shows the same two bars for every message, and the search does not look into messages.
- Blurred photos are uncovered one by one, until the chat closes or a purge.
- With drafts off, unsent text goes when the user opens another chat.
- Trackers are removed from web links (`LinkCleaner`) in text that is sent, copied, or shared. The part after `#` never changes, because it holds the keys of connection links.
- Decoded pictures, profile pictures, search results, tags, the open photo, message info, and a waiting attachment go with a purge too. The photo is shared from memory.
- Unsent drafts and [submitted messages](#sending) are the exception: `ShellModel` keeps them in memory through a purge, so switching apps does not lose text. An explicit **Lock now** discards drafts and failed messages, and lets the others go out.
- `AlertContent` limits what message text reaches the system's notification store, outside the app's own memory. By default a notification says only that there is something new, not even from how many chats. With messages hidden in the chat list, notifications never show them either. Disappearing messages and hidden text never show. Opening the app removes all notifications.
- There are no link previews. Making one means asking a stranger's server from this device, past the proxy and private routing of the core, and showing it the IP address. Received previews are not shown either. This stays so unless the core can fetch them through its own proxy.
- A backup is copied and unpacked with complete protection, and its passphrase stays in memory.
- Recordings and raw videos exist only until they are encrypted. See [Photos and files](#photos-and-files).
- Swift cannot reliably wipe strings from memory. Purging releases them and no more.
- The cover is an overlay, and sheets sit above the root view. Every sheet gets its own through `privacyShield`. A purge also closes the open sheet.

## Layout

| Posture | Usable size beside the Duo rail | Layout |
| --- | --- | --- |
| Folded portrait | 382 x 678 | List, thread pushed |
| Folded landscape | 594 x 466 | List, thread pushed |
| Unfolded portrait | 669 x 951 (no rail) | List, thread pushed |
| Unfolded landscape | 867 x 669 | List beside thread |

`LayoutMetrics` decides from the measured container. Height includes the safe area, so the keyboard never changes the posture. Folding with a thread open pushes that thread.

## Deploy to a phone

- Set `APP_DEVELOPMENT_TEAM` in `Config/Local.xcconfig`, and build the core first.
- `make device` installs a Release build on the paired iPhone and checks that it is alive after 4 seconds.
- `make ota` publishes a signed Release IPA to an optional self-hosted OTA target. Copy `Config/Local.ota.example.sh` to `Config/Local.ota.sh` and fill it in. The receiver on the server must allow the `nordveil` slug.

## Not built yet

- Instant notifications, and opening a chat from a notification.
- Adding relays to a channel, and running one's own.
- Calls. The preference can be set, because it tells contacts what to expect.
- Choosing the database passphrase.
- Hidden profiles, and verifying group members.
- A screen for the server operators' conditions of use, which upstream's app shows during onboarding. The core does not enforce them.

## Before the App Store

- [x] Final name and bundle ID without "SimpleX": Nordveil, `com.berserkresults.nordveil`. The bundle ID cannot change after the first upload. `make release-gate` rejects the old placeholders.
- [ ] Written permission from SimpleX Chat Ltd for App Store distribution.
- [x] Original icon and artwork.
- [ ] Public source repository, linked in the app and the listing, with a tag for each build.
- [ ] "Unofficial" and "Compatible with SimpleX network" in the description. No upstream logo or screenshots.
- [ ] Encryption export answers. Upstream declares its use exempt (`ITSAppUsesNonExemptEncryption` is false). This repo leaves the key out, so you make that declaration yourself.
- [ ] Reporting, blocking, and contact details for user-generated content (guideline 1.2).
- [ ] Privacy policy and privacy manifest.
- [ ] Decide on `simplex:` links. Both apps can claim the scheme and iOS picks one. `https://simplex.chat` links open only upstream's app.
