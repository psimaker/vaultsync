# 106 — Restore a deleted note from its conflict copy, and check the note when acting

**Status.** Accepted.

**Context.** When another device's deletion wins against an edit on the iPhone, Syncthing keeps the edit as a conflict copy and deletes the note: the copy holds this iPhone's only text of it. The comparison showed "Cannot Load Files" without choices, while the skip, "Keep Current Note" on a page loaded earlier, and a deletion in Files each deleted the copy.

**Decision.** A copy whose note is missing shows its text and two choices, each confirmed in an alert with Cancel: "Restore Note", which discards nothing, and "Delete Conflict Copy". Keep Both and the line diff are left out; the skip appears only beside the three ordinary choices. A copy too large to show offers only "Restore Note", since deleting the only text needs it seen.

Each of these actions checks in the bridge, when it acts, the state the user chose on:

- The read answers `error:not found` for a missing entry; the page keys on that answer, never on an error's text.
- "Keep Current Note" removes the copy only while the note is a regular file.
- "Restore Note" renames the copy to the note's name without replacing anything (`RENAME_NOREPLACE`, `RENAME_EXCL`).
- "Delete Conflict Copy" removes the copy only while nothing is at the note's name.
- The skip checks the note before writing the filters, after it, and before each removal; a note missing after the write takes the added lines out again.

A refusal removes nothing further and keeps the copies left. Its answer carries no path or name (decision 095); after its alert the page reloads, or closes if a skip removed a copy.

Rejected: offering only "Restore Note" and leaving a deletion to Files, where nothing is shown or asked. Restoring the note automatically, which would undo another device's deletion without the user's act (decision 002).

**Consequences.** A note deleted on purpose elsewhere stays deleted until restored here; then it syncs to the other devices again. "Keep Current Note" and "Delete Conflict Copy" check the note, then remove the copy; a change in between is not caught. Nothing else reloads the page. "Keep Conflict Copy" and Keep Both are unchanged: from a page loaded earlier, "Keep Conflict Copy" writes the copy over whatever the note holds then.

**Links.** #604; decisions 002, 095, 103.
