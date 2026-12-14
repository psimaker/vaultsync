# 108 — Anchor and escape the skip's filter lines, and remove only ignored copies

**Status.** Accepted.

**Context.** "Always skip on this iPhone" wrote the note's path and `<stem>.sync-conflict-*` to `.stignore`, then removed the note's conflict copies by name. Syncthing reads them as patterns: a name with pattern syntax or outer whitespace filtered other notes or none, each line also matched the same path inside every subfolder, and a top-level `#include …` name could stop the folder. A removed copy the filters did not ignore was deleted on the other devices (#617).

**Decision.**
1. One encoder, in the bridge, builds `/<path>` and `/<path without extension>.sync-conflict-*<extension>`, cut by `filepath.Ext` as Syncthing names copies. `\ * ? [ ] { }` get a backslash; trailing whitespace, which the parser trims, becomes a one-character class. A path with a line break or invalid UTF-8 gets no lines. The lines follow the user's, which keep their order and win.
2. Under `ignoresMu`, held by every bridge write of `.stignore`, the skip parses with Syncthing's parser the two lines alone, the current filters, and the exact content it then writes. It refuses, changing nothing, unless the lines alone match the note and its copies, and the new filters load, ignore the note and each copy to be removed, and newly ignore nothing else in the note's directory or in one whose path differs only in case, except regular files named as its copies.
3. A copy is removed only if that parse ignores it.
4. Sync Filters asks the bridge whether a line is, byte for byte, a first line it builds. Pairs from 3.0.1 and older stay recognized and are removed as the lines found.

Rejected: escaping in the app, a second encoder; rewriting existing pairs without the user.

**Consequences.**
- Each refusal is a whole text without a path; tests hold them.
- A Syncthing bump re-runs `TestIssue617_TheLinesFilterTheNoteAndItsCopiesOnly`, the canary for a parser change.
- An outside edit of `.stignore` between check and write is overwritten; one after the write, or of an included file, can change what is ignored before the removal.
- Not covered: pairs from 3.0.1 or older; a case-only sibling created after the skip; the linked glob library (gobwas/glob v0.2.3), which matches no class beside non-ASCII text, so such names ending in whitespace are refused; a scan that started before the write.

**Links.** #617; decisions 002, 069, 106.
