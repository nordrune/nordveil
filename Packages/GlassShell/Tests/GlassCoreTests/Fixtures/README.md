# Recorded core replies

These files hold replies and events from the pinned upstream core, one JSON object per line.

- `core-v7.1.10.jsonl`: chats, links, and groups.
- `settings-v7.1.10.jsonl`: profiles, incognito, preferences, servers, and the info screens.
- `messages-v7.1.10.jsonl`: edits, reactions, forwarding, message info, unread marks, and notes.
- `files-v7.1.10.jsonl`: photos and files, sent, received, and cancelled.
- `parity-v7.1.10.jsonl`: app settings, tags, retention, search, disappearing messages, server counters, profile pictures, and a channel (recorded on 2026-12-30 with alice and bob).
- `media-v7.1.10.jsonl`: voice messages, videos, edited captions, refusals, and a message that waited for a closed store (recorded on 2026-12-30 with alice and bob).
- `archive-v7.1.10.jsonl`: a good backup from import to the last check, one that is cut in half, and one with 64 changed bytes (recorded on 2026-12-30). Each letter is another core.

Each line has the profile (`who`), the command (`cmd`) for replies, and the untouched JSON.

They were recorded on 2026-12-29 by linking the archives from `make core` into a small program (for macOS, and for the Simulator in the last three files) and sending commands for three throwaway profiles (alice, bob, carol). The databases are deleted, so the links and queue IDs lead nowhere.

In the settings file, L is a profile of its own, and A, B, and C know each other. The errors in it are real refusals.

Changes to the recordings: repeated lines and most of the migration list are dropped, upstream's preset contact card has no picture, the pictures of the relays (upstream's logo) are replaced with an empty JPEG in every file, the path of the exported file is shortened, the previews inside photo and video messages are replaced with the start and end of a JPEG, and the paths of the backups are shortened.

Record them again when the pin moves.
