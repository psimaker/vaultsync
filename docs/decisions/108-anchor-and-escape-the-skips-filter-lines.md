# 108 — Anchor and escape the skip's filter lines, and remove only ignored copies

**Status.** Accepted.

**Context.** "Always skip on this iPhone" wrote the note's path and `<stem>.sync-conflict-*` to `.stignore` and removed the copies at once. As patterns, both lines could filter other notes, miss the note or stop the folder. Removed copies the filters missed, or that a scan with the old filters found gone, were deleted on other devices (#617).

**Decision.**
1. One encoder in the bridge builds `/<path>` and `/<path without extension>.sync-conflict-*<extension>`: `\ * ? [ ] { }` get a backslash, trailing whitespace a one-character class; a path with a line break or invalid UTF-8 gets none. The lines follow the user's, which win.
2. The skip's first bridge call holds the app's lock and `ignoresMu`, which every bridge write of `.stignore` holds and counts, and parses the lines alone, the current filters and the result with Syncthing's parser. It writes only if the lines alone take the note and its copies, and the new filters load, take both, and newly take nothing else in the note's directory or its case variants but named copies. A paused vault, or filters that set `#escape`, get nothing written.
3. The second call lists the copies the written filters ignore, scans them through the folder's queue (after any running scan, loading the lines), and removes them only while the note's directory, the write count, the lines on disk and the engine's patterns are unchanged. Otherwise, or on any failure once it knows the note's path, it removes nothing and takes its lines out again.
4. Sync Filters asks the bridge to recognize a pair it built; older pairs stay recognized.

Rejected: escaping in the app; rewriting existing pairs; removing copies with the write.

**Consequences.**
- Each refusal is a whole text without a path.
- A Syncthing bump re-runs the parser canary `TestIssue617_TheLinesFilterTheNoteAndItsCopiesOnly`.
- A paused vault, a failed scan, a moved directory or a filter change keeps the copies and the note syncing. The lines stay only when their take-out fails too, as when the engine stops meanwhile; the next skip finds them.
- Not covered: an outside edit of `.stignore` or an included file after the last check; pairs from 3.0.1 or older; a later case-only sibling; names ending in whitespace beside non-ASCII text, refused for the linked gobwas/glob v0.2.3.

**Links.** #617; decisions 002, 069, 106.
