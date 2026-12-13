# 106 — Restore a deleted note from its conflict copy, and check the note when acting

**Status.** Accepted.

**Context.** When a deletion on another device wins against an edit made on the iPhone, Syncthing keeps the edit as a conflict copy and applies the deletion: the copy holds this iPhone's only text of the note. The comparison showed "Cannot Load Files" without a choice, while "Always skip on this iPhone", "Keep Current Note" on a comparison loaded before the deletion, and a deletion in Files each deleted the copy.

**Decision.** A copy whose note does not exist shows its text and two choices, each confirmed in an alert with Cancel: "Restore Note", which discards nothing, and "Delete Conflict Copy". Keep Both and the line diff are left out, and the skip appears only beside the three ordinary choices. A copy too large to show offers only "Restore Note": deleting needs the text seen (decision 041).

Every action checks in the bridge, when it acts, the state the user chose on:

- The read answers `error:not found` for a missing entry; the page is keyed on that answer, never on an error's text.
- "Keep Current Note" removes the copy only while the note is a regular file.
- "Restore Note" renames the copy to the note's name without replacing anything (`RENAME_NOREPLACE`, `RENAME_EXCL`).
- "Delete Conflict Copy" removes the copy only while nothing is at the note's name.
- The skip checks the note before it writes the filters, after the write, and before each removal. A note found missing after the write takes the added lines out again and keeps the copies left.

A refusal changes nothing and answers a fixed text without a path or a name (decision 095); the app shows an alert and reloads the page.

Rejected: offering only "Restore Note" and leaving a deletion to Files, where nothing is shown or asked. Restoring the note automatically, which would undo another device's deletion without the user's act (decision 002).

**Consequences.** A note deleted on purpose elsewhere stays deleted until restored here; restored, it syncs to the other devices again. "Keep Current Note" and "Delete Conflict Copy" check the note and then remove the copy: a change of the note between the two is not caught. The page does not watch its files; it reloads only after a refusal.

**Links.** #604; decisions 002, 041, 095, 103.
