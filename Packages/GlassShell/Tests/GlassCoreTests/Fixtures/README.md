# Recorded core replies

Both files hold replies and events from the pinned upstream core, one JSON object per line. `core-v7.1.10.jsonl` covers chats, and `settings-v7.1.10.jsonl` covers profiles, incognito, preferences, servers, and the info screens. Each line has the profile (`who`), the command (`cmd`) for replies, and the untouched JSON.

They were recorded on 2026-12-29 by linking the archives from `make core` into a small macOS program and sending commands for three throwaway profiles (alice, bob, carol). The databases are deleted, so the links and queue IDs lead nowhere.

In the settings file, L is a profile of its own, and A, B, and C know each other. The errors in it are real refusals.

Changes to the recordings: repeated lines and most of the migration list are dropped, upstream's preset contact card has no picture, and the path of the exported file is shortened.

Record them again when the pin moves.
