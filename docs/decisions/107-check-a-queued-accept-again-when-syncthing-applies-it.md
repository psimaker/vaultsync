# 107 — Check a queued accept again when Syncthing applies it

**Status.** Accepted.

**Context.** The bridge checks an accept when it queues it in Syncthing's configuration; Syncthing applies it after the changes ahead, however long they take (006). Meanwhile the target could get files, be replaced or removed, or a link be repointed, and the accept synced into it unchecked, merge confirmation or not (104, #517).

**Decision.**
1. Before its checks, or once it has made it, the bridge notes the target directory's device and inode numbers.
2. When Syncthing takes the change, the function it runs refuses the accept if a configured folder is at, in or around the path by text (behind the check in the bridge, which counts queued changes, #575), if the path has other numbers or none, or if the target holds more than `.obsidian` without a confirmation.
3. The disk reads run on their own goroutine with a 3-second deadline, under Syncthing's 10-second stop timeout, so a stop never leaves the configuration loop behind to save an older configuration. A read that misses the deadline refuses the accept.
4. A refusal changes neither the configuration, `config.xml` nor the disk. An accept answered in time gets one fixed text without a path; one answered "not confirmed" returns to Pending Shares, as after a refusal by Syncthing (006).
5. The function takes no bridge lock and reads no configuration but its copy.

Rejected: a verifier subscribed to the configuration (006), called under its lock, so disk reads would block every reader; and comparing resolved paths there, adding disk lookups to the loop.

**Consequences.**
- From the bridge's check on, a confirmation holds for the directory too: its content may change, the directory may not.
- Storage that stops answering holds the loop for one deadline, also across a restart; until it answers, accepts are refused at once.
- Storage that renumbers a directory between the check and the take refuses the accept; not measured on a device.
- Not covered: the open merge question (104), the folder you gave VaultSync access to, and the moment between the take and Syncthing's start in the folder. A folder name recorded as consent (060) outlasts a refusal: the next accept of that share, tapped or automatic, combines what is at the name then.
- No persisted state changes.

**Links.** #517, #575; decisions 001, 006, 060, 102, 104.
