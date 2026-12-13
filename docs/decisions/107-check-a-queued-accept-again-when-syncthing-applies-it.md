# 107 — Check a queued accept again when Syncthing applies it

**Status.** Accepted.

**Context.** The bridge checks an accept when it hands it to Syncthing's configuration queue. Syncthing applies it once the changes ahead are through, which the bridge does not bound (006). Meanwhile files could be put into the target, the target replaced or removed, or a link pointed elsewhere, and the accept synced into a folder no check had seen. A merge confirmation, bound to the path (104), carried over to whatever directory was there (#517).

**Decision.**
1. Once the target exists, the bridge notes the directory its path leads to.
2. The function handed to Syncthing's queue checks again when Syncthing takes the change: the path still leads to that directory; without a confirmation, it holds nothing but `.obsidian`; no folder of the configuration it lands in is at, in or around the path by text. That last check is a second look behind the floors, which count queued changes (#575).
3. A refusal leaves the configuration and `config.xml` as they are and adds nothing to the disk. An accept answered in time gets one fixed text without a path. One answered "not confirmed" is then neither queued nor configured, and the app shows the share under Pending Shares again, as after a refusal by Syncthing (006).
4. The function takes no bridge lock and reads only the configuration copy it is given.

Rejected: a verifier subscribed to the configuration, as 006 proposed. Syncthing calls it under the configuration's lock, so its disk reads would block every reader, and it would have to find the accept among all changes. Also rejected: judging the overlap there by where paths lead, which adds disk lookups to Syncthing's loop.

**Consequences.**
- From the bridge's check on, a confirmation holds for the directory as well as the path: its content may change, the directory may not.
- The check reads the disk on Syncthing's configuration loop without a deadline, as the floors do under the bridge's lock; a slow read delays later changes.
- Storage that renumbers a directory between the check and the take refuses the accept once; not measured on a device.
- Not covered: the time while the merge question is open (104), the selected folder, and the moment between the check and Syncthing's start in the folder.
- No persisted state changes.

**Links.** #517, #575; decisions 001, 006, 007, 096, 102, 104.
