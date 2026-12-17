# 111 — Pull a missing file's newer version instead of recording a deletion

**Status.** Accepted.

**Context.** Syncthing replaces a file in two steps: it removes the old file, then renames the downloaded one into place. When the rename fails, or VaultSync is closed in between, the next scan records a deletion with the scan's time, which wins over the other device's edit: the note is deleted on every device, its text left only in a conflict copy, or lost when the note was itself one (#636, syncthing/syncthing#10989). Rename detection records the same deletion after the puller moved the note to a conflict copy. And after a failed removal, or a failed check of the parent directories, the puller took most errors for "already deleted": the file stayed, and the next scan sent it back to every device.

**Decision.**

1. In a send-receive folder, a scan records no deletion for a missing regular file, in its deletion pass or through rename detection, while the global version is a regular file, neither deleted nor invalid, with other blocks and changes this device lacks. The pull brings that version, also after a restart, since a folder's first scan runs before its first pull. Ignored, unsupported and receive-only entries, directories, symlinks and metadata-only changes keep upstream's behavior.
2. The puller counts an item as deleted only when `osutil.IsDeleted` does, as the scanner does. Any other error is a pull error, retried.
3. Both live in fork patch 013 (004).

Rejected: renaming over the old file, which covers the plain replacement only, not the conflict branch, versioning or Windows; tying the rule to the temporary file, which Syncthing removes after 24 hours.

**Consequences.**

- A note deleted here while a newer version waits comes back with that version.
- A version no connected device can send holds the deletion back until a pull succeeds or the device that has it leaves the folder; the pull is retried with Syncthing's backoff, and scan and pull do not start each other.
- A lasting error keeps the item failing at every retry; before, it came back on every device.
- A scan reads the database once more per missing file: 5,000 reads took 34 to 40 ms on an Apple silicon Mac.
- A Syncthing bump carries the patch onto upstream's reworked deletion pass and rename detection.

**Links.** #636; syncthing/syncthing#10989; decisions 002, 004.
