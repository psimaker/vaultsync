# 001 — Two Syncthing folders never overlap on disk (three enforcement layers)

**Status.** Accepted. Amended by 082 and 102.

**Context:** A server sharing more than one vault could hand the second share the same local folder as the first (1.6.0–1.7.0) or a subfolder inside an existing vault (1.7.1). Overlapping folders sync each other's content as their own — deleting the stray copy on any peer would have deleted the inner vault everywhere (#45).

**Decision:** The no-overlap invariant (equal, nested, or containing paths) is enforced in three independent layers, each with its own tests: the Go hard floor (`AcceptPendingFolder`/`AddFolder` reject with `folderPathOverlapError`), the Swift mapping (`VaultManager.resolveSharePath` returns `nil` rather than an overlapping path), and the launch shield (`PathCollisionGuard` pauses already-overlapping folders exactly once).

**Why:** The single-layer version failed twice — both #45 bugs lived in the Swift mapping. The Go floor backstops future mapping bugs, the Swift layer turns a hard engine error into user guidance, and only the shield catches damage that predates the fix.

**Rejected alternative:** Enforcing only in the Swift mapping — the proven failure mode; a bug there would silently re-open the hole with no backstop.

**Links:** #45, PR #47 (same-folder merge, 1.7.1), PR #51 (nesting, 1.7.2). Since 082 (#330) the path repair holds the floor too: `SetFolderPath` refuses a path that overlaps another folder's, and the reconcile holds both folders of a pair whose new paths would overlap. Since #341 the floor also counts an accept still queued in the engine as a folder: `AcceptPendingFolder`, `AddFolder` and `SetFolderPath` hold a path against the path it asked for (006). Since 102 (#441) the floor judges two paths by where they lead as well as by their text, a queued accept's path too. Since #575 a path repair or an add still queued in the engine counts the same way, at the path it puts its folder at (006).
