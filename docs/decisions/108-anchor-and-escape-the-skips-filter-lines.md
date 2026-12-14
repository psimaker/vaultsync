# 108 — Anchor and escape the skip's filter lines, and remove only ignored copies

**Status.** Accepted.

**Context.** "Always skip on this iPhone" wrote the note's path and `<stem>.sync-conflict-*` to `.stignore`, then removed its conflict copies at once. Syncthing reads both lines as patterns, which could filter other notes, miss the note or stop the folder. A removed copy the filters did not ignore was deleted on the other devices, as was one that a scan with the old filters found missing (#617).

**Decision.**
1. One encoder in the bridge builds `/<path>` and `/<path without extension>.sync-conflict-*<extension>`: `\ * ? [ ] { }` get a backslash, trailing whitespace a one-character class; a path with a line break or invalid UTF-8 gets none. The lines follow the user's, which win.
2. The skip is two bridge calls. The first, under the app's lock and `ignoresMu`, which every bridge write of `.stignore` holds and counts, parses with Syncthing's parser the lines alone, the current filters and the content it writes. It writes only if the lines alone take the note and its copies, and the new filters load, take both, and newly take nothing else in the note's directory, or its case variants, but files named as copies. A paused vault, or filters that set `#escape`, get nothing written.
3. The second lists the copies the written filters ignore, scans them through the folder's own queue, which waits for a running scan and loads the lines, and removes them only while the write count, the lines on disk and the engine's patterns are unchanged. Otherwise it removes nothing and takes its lines out again, with one refusal.
4. Sync Filters asks the bridge whether a line is a first line it builds; older pairs stay recognized.

Rejected: escaping in the app; rewriting existing pairs; removing copies right after the write.

**Consequences.**
- Each refusal is a whole text without a path.
- A Syncthing bump re-runs the parser canary `TestIssue617_TheLinesFilterTheNoteAndItsCopiesOnly`.
- A paused vault, a failed scan or a filter change before the removal keeps the copies and the note syncing.
- Not covered: an outside edit of `.stignore` after the last check, or of an included file; pairs from 3.0.1 or older; a case-only sibling created after the skip; names ending in whitespace beside non-ASCII text, refused since the linked gobwas/glob v0.2.3 cannot match them.

**Links.** #617; decisions 002, 069, 106.
