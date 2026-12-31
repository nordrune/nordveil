# Privacy policy

Effective December 31, 2026. This policy covers Nordveil, an unofficial third-party iOS client compatible with the SimpleX network.

## What Nordveil collects

Nothing. There is no Nordveil account, no analytics, no telemetry, no advertising, and no server of ours that the app talks to. The maintainers cannot see your profile, contacts, messages, or files, and cannot recover them.

## What stays on your device

- Profiles, contacts, groups, and messages are in an encrypted SQLite database (SQLCipher). Its passphrase is in the iOS Keychain. Both stay out of device backups.
- Attachments the app stores are encrypted. Opening or sharing one makes a temporary decrypted copy, which is deleted afterwards.
- Unsent drafts are in the Keychain of this device until you send or delete them. You can turn this off.
- What you share into Nordveil from another app is copied into a protected folder on this device. The copy is deleted when you pick a chat or cancel, when you leave the app, and otherwise the next time the app starts, once it is older than 10 minutes. It stays out of backups.
- App settings, such as the lock and the layout, are kept by iOS on the device. They contain no messages or contacts.

Backups leave the app only when you export one or move to a new iPhone. Whoever has a backup and its passphrase can read your chats.

## What leaves your device

- **Messages and files** go through relay servers with end-to-end encryption. A relay cannot read them. Like any server, one that your device connects to sees its IP address and when it connects.
- **Relays** are your choice. The preset ones are run by third parties under their own terms. You can turn them off or enter your own under **Settings > Network and servers**.
- **The people you connect to** get the profile name and picture you share with them, or a random name if you choose incognito. They keep their own copy of what you send.
- **Calls** are set up through your message relays with end-to-end encryption, like messages. The sound and the pictures then travel outside of them:
  - They go through a call relay (TURN server) unless you turn off **Settings > Calls > Always use a relay**. The relay sees the IP addresses of both sides, when you talk, and how much data passes. It cannot hear or see the call.
  - Without that setting, both devices connect directly when they can, so the person you call can see your IP address. A STUN server is asked for that address first, and sees it too.
  - The preset call servers are run by SimpleX Chat Ltd. You can enter your own instead. Their logins stay in the encrypted database, and are part of your backups.
  - Sound and pictures are encrypted end to end by the core. If the other app does not support that, the call says so. Before a call you made goes on that way, you are asked.
  - Nothing of a call is recorded. The chat keeps a line that says when it was and how long it took.
  - With **Use the iPhone call screen**, iOS learns that you are in a call. It gets the name only if your notifications may show names, or while you have the app open and unlocked. Calls are kept out of the list of recent calls.
- **Notifications** use iOS background refresh. No push server is told about your messages.

Links you open, including the ones in this policy, go to your browser and follow the policy of that site.

## Permissions

The camera, microphone, local network, Face ID, and notifications are used only for the feature that asks for them. You can refuse or withdraw each one in iOS Settings.

The app never reads your photo library and never asks to. Photos and videos come from the system's picker, which hands over only the ones you choose. If you save a photo from the share sheet, iOS may ask to let the app add it to your library.

## Apple

Apple handles the download and, if you agreed to it on your device or use TestFlight, may give the maintainers crash reports and the feedback you send. Apple's privacy policy covers that.

## Deleting your data

Delete a chat or a profile in the app, or delete the app to remove its database. Copies that other people have stay with them.

## Upstream

The SimpleX core and protocols come unchanged from SimpleX Chat Ltd. Its [privacy policy and conditions of use](https://github.com/simplex-chat/simplex-chat/blob/v7.1.10/PRIVACY.md) describe the network and the servers it presets. Nordveil is not affiliated with it.

## Changes and questions

Changes appear in this file, with their history, in the [Nordveil repository](https://github.com/nordrune/nordveil). Ask questions there in an issue, and report security problems as described in [SECURITY.md](SECURITY.md).
