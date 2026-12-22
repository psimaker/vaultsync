# 102 — Compare folder paths by resolved location, not only by text

**Status.** Accepted. Amends 001 and 058.

**Context.** Two folders never overlap on disk (001). The bridge's floor, `folderPathOverlapError`, is asked by `AddFolder`, `AcceptPendingFolder` and, since 082, `SetFolderPath`. It compared the two paths as text: cleaned, in lower case, equal or one a prefix of the other. But one directory can have several spellings:
- through a symbolic link above it or in its place;
- through the system's own link: on Apple's systems `/var` and `/tmp` lead to `/private/…`;
- on a volume that does not tell them apart, through a name in another Unicode normalization. APFS is such a volume on the Mac, and on the iPhone since iOS 11 (Apple's APFS guide).

The engine syncs through such a spelling: the kernel follows the link, and the engine's watcher resolves the folder's root too. `TestIssue441_…` gave the floor one directory under two spellings, for an add, an accept and the path repair, and each one went through.

The Swift layers above resolve a path that exists before they compare (`FolderPathReconciler.canonical`), and they compare names by canonical equivalence. No such pair from the app is known. But the floor is there for the day the mapping above it is wrong (001), and here it would not have held.

The text has a strength of its own. `canonical` returns a path that does not exist as given, `/private` and all, while it strips `/private` from one that exists. So when a folder's directory is gone and lay inside a candidate that exists, only the bridge's text holds the overlap (#539).

**Decision.**
1. **Three verdicts.** The floor refuses when any of three verdicts finds the same directory, one inside the other, or one around the other. Its texts are unchanged. The text is asked first, so a pair the text refused before gets the same answer from the floor, for an add and for the repair. An accept asks the direct-subfolder rule (058, point 3 below) first, and that rule can now refuse a path before the floor does; the path is refused either way.
   - *The text.* Today's comparison: cleaned, in lower case, equal or a boundary-aware prefix. Since this record, also in Unicode NFC, after the lower case.
   - *The resolved text.* Each path is resolved through its nearest existing directory. The part that exists is read back as the system names it. The part that does not exist yet (a new share's folder, a folder whose directory is gone) is appended as spelled. The result is then compared as the text is.
     - On Darwin the directory is opened, and its path is read back through the handle (`fcntl` with `F_GETPATH`). This reads that directory only.
     - Where that fails, and on every other system, the path is walked one element at a time (`filepath.EvalSymlinks`). This also reads each directory above it.
     - The two paths of a comparison are always resolved the same way: never one resolved and one as given, never one by the handle and one by the walk.
   - *The file number.* The directories the two paths name, where they exist, are compared by device and file number: with each other, and each with the directories that hold the other path. Those are the directories the path's spelling passes through, and the directories the kernel climbs to (`..`) from where the path leads; for a path whose last part does not exist yet, from its nearest existing directory. The climb ends at the top, at a directory it cannot read, or after 64 steps. The kernel follows every link on the way, and a volume that takes two names for one directory answers with one file number for both. A folder whose directory is gone has no file number, and its nearest parent is never taken in its place.
2. **A path that cannot be resolved.** A path whose directory does not exist is resolved through its nearest existing parent. A path that cannot be read gives no resolved form and no file number, and the text decides for it as before. Unreadable means permission refused, a loop of links, or a link that leads nowhere. Nothing is refused only because it is unreadable. A path that is not absolute is compared as text only, and the working directory is never read for it.
3. **The selected folder.** A direct subfolder of the selected folder is judged by where it leads (058), with the same resolution. By file number, the directory above where the subfolder leads must also be the selected folder; for a subfolder that does not exist yet, the directory its parent names, which must exist.
4. **Nothing is stored.** The configured path stays as the app gave it. Nothing is written, recorded or migrated. The refusals are the texts of 001, 058 and 082.
5. **The lock.** The check runs under the bridge's lock, as the marker check of 063 does. The new path of an add, an accept or a repair is looked up once for the whole call, so every comparison sees it the same way. Each configured folder's path costs, for its comparison:
   - one lookup for each element of the path, to resolve it (on Darwin, one open of the nearest existing directory instead, where that answers);
   - one `stat` of each directory that holds it, for the file numbers, where the new path's directory exists.

   No content is read, and no deadline bounds the lookups (Not covered).

**Why.** The floor holds whatever the layers above compute (001). A spelling that the system resolves is the same directory to the engine, so it must be the same directory to the floor. Each verdict covers what another cannot:
- the text judges paths whose directories are gone, and holds the `/private` case above;
- the resolved text judges a link anywhere in either path, and a folder whose directory is gone but is configured through a link that is still there;
- the file number holds where resolution is refused, and judges the names a volume folds beyond lower case and NFC.

Keeping the text is what makes the change refuse more and never less.

**Rejected alternatives.**
- *The resolved path alone.* `EvalSymlinks` keeps the spelling it is given, so `CAFÉ` stays `CAFÉ` on APFS, and a variant in case or normalization would pass. Where resolution is refused, nothing would remain.
- *The file number alone.* It cannot judge a folder whose directory is gone. A new path that does not exist yet it judges only by the directory it would be made in, so a gone folder and a new path at its place are no pair to it.
- *A resolved path compared with one as given.* A path that exists and one that does not would then be compared in two forms. That is the gap in the Swift layers' keys (#539).
- *Failing closed on a path that cannot be read (039).* One folder in a container the app can no longer reach would then refuse every add and every accept, with no way out. The text still decides, so no decision rests on a default.
- *Storing the resolved path in the configuration.* It changes persisted state and the reconcile's mapping (003, 082), and it gains nothing.
- *Resolving in the Swift layers only.* That is the failure mode of 001.

**Measured on an iPhone** (iOS 27.2.1, 2026-12-18 and 2026-12-22).
- *Inside the app's sandbox*, `F_GETPATH`, the walk over the directories and `realpath` all answer, for the selected folder and for a vault: in another app's folder on the iPhone's own storage after at most 1.07 ms, on iCloud Drive with the vault downloaded after at most 0.36 ms. A path that does not exist yet ends with "no such file", as the resolution expects.
- *An accept beside a vault whose download was removed* was up to date after 2.1 seconds.
- *The iPhone's volume tells case apart and does not tell NFC and NFD apart (#540).* Lowercasing therefore refuses more than it needs to there, never less, and NFC is needed.

Where both lookups are refused, the floor still holds by the text and the file number:
- one directory under two spellings, the names a volume folds included;
- a folder inside or around another whose directory exists, through a link anywhere in either path or not;
- a new path inside another folder's directory, by the directory it would be made in.

It then no longer holds a folder whose directory is gone against a new path at its place or inside it, where one of the two is spelled through a link. No layer holds this one: the Swift layers compare a path that does not exist as given (#539).

*Not measured:* Obsidian's own folder, an accept with about ten vaults, and another file provider.

**Not covered.**
- The Swift layers keep their own keys (#539).
- The Hub and the desktop agent compare paths with `join.PathsOverlap` (`hub/join`).
- A link made, or a directory moved into place, between the check and the write.
- `SetFolderPath`'s no-op check stays textual. A second spelling of a folder's own directory reaches "the folder's own directory still exists" and is refused, as before.
- No deadline bounds the lookups under the bridge's lock. A configured folder's path on storage that does not answer holds every add, accept and repair, and everything else that waits for the lock, until it answers. No bound is decided.
- The text folds to lower case before NFC, and that order stays: NFC first would tell apart two spellings that the old comparison took as one. It leaves one canonically equivalent pair apart, a capital I with a dot above (U+0130) against an I followed by the combining dot (U+0307). Where the directory exists, the file number holds it.
- The direct-subfolder rule compares its text without regard to case but without NFC, as before. The app builds the subfolder's path from the selected folder's own string, so the two cannot differ in normalization there.

**Links.** #441, #330, #539, #540; decisions 001, 003, 039, 058, 063, 082; `TestIssue441_…` in `go/bridge`; `Issue441LinkedPairShieldTests` in the app's tests.
