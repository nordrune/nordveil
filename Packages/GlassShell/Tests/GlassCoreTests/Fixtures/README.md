# Recorded core replies

These files hold replies and events from the pinned upstream core, one JSON object per line.

- `core-v7.1.10.jsonl`: chats, links, and groups.
- `settings-v7.1.10.jsonl`: profiles, incognito, preferences, servers, and the info screens.
- `messages-v7.1.10.jsonl`: edits, reactions, forwarding, message info, unread marks, and notes.
- `files-v7.1.10.jsonl`: photos and files, sent, received, and cancelled.

 Each line has the profile (`who`), the command (`cmd`) for replies, and the untouched JSON.

They were recorded on 2026-12-29 by linking the archives from `make core` into a small program (for macOS, and for the Simulator in the last two files) and sending commands for three throwaway profiles (alice, bob, carol). The databases are deleted, so the links and queue IDs lead nowhere.

In the settings file, L is a profile of its own, and A, B, and C know each other. The errors in it are real refusals.

Changes to the recordings: repeated lines and most of the migration list are dropped, upstream's preset contact card has no picture, the path of the exported file is shortened, and the previews inside photo messages are replaced with the start and end of a JPEG.

Record them again when the pin moves.
