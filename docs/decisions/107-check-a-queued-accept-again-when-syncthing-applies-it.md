# 107 — Check a queued accept again when Syncthing applies it

**Status.** Accepted. Amends 006 and 104.

**Context.** The bridge checked an accept only when queueing it in Syncthing's configuration, which applies it once the changes ahead are through (006). Meanwhile the target could get files, be replaced or removed, or a link be repointed, even after a merge confirmation (104, #517).

**Decision.**
1. The bridge notes the device and inode numbers its checks read for the target directory, or those of the directory it makes for a missing one.
2. When Syncthing takes the change, its function refuses the accept if a configured folder is at, in or around the path by text (behind the check in the bridge, #575), if the path has other numbers or none, or if the target holds more than `.obsidian` without a confirmation.
3. The disk reads run on their own goroutine with a 3-second deadline, so one check holds a stop for at most 3 seconds; past Syncthing's 10-second stop timeout the loop is left behind and saves an older configuration. A missed deadline refuses the accept.
4. A refusal changes neither the configuration, `config.xml` nor anything on disk; a folder the bridge made for a missing target stays, empty. An accept answered in time gets a fixed text without a path; one answered "not confirmed" returns to Pending Shares (006).
5. It takes no bridge lock and reads only its configuration copy.

Rejected: a verifier subscribed to the configuration (006), called under its lock, where disk reads block every reader; and comparing resolved paths there, costing disk lookups.

**Consequences.**
- A confirmation now holds for the directory: its content may change, the directory may not.
- Storage that stops answering holds the loop for one deadline, also across a restart, and accepts are refused at once until it answers; on storage answering just under the deadline, the holds of several queued accepts add up.
- Storage that renumbers a directory between check and take refuses the accept; not measured on a device.
- Not covered: the open merge question (104), the folder you gave VaultSync access to, and the moment between the take and Syncthing's start. A folder name recorded as consent (060) outlasts a refusal: the share's next accept, tapped or automatic, combines what is at the name then.
- No persisted state changes.

**Links.** #517, #575; decisions 001, 006, 060, 102, 104.
