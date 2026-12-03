# 102 — The overlap floor judges where a path leads, not only how it is spelled

**Context.** Two folders never overlap on disk (001). The bridge's floor, `folderPathOverlapError`, is asked by `AddFolder`, `AcceptPendingFolder` and, since 082, `SetFolderPath`. It compared the two paths as text: cleaned, in lower case, equal or one a prefix of the other. But one directory can have several spellings:
- through a symbolic link above it or in its place;
- through the system's own link: on Apple's systems `/var` and `/tmp` lead to `/private/…`;
- on a volume that does not tell them apart, through a name in another Unicode normalization. APFS is such a volume on the Mac, and on the iPhone since iOS 11 (Apple's APFS guide).

The engine syncs through such a spelling: the kernel follows the link, and the engine's watcher resolves the folder's root too. `TestIssue441_…` gave the floor one directory under two spellings, for an add, an accept and the path repair, and each one went through.

The Swift layers above resolve a path that exists before they compare (`FolderPathReconciler.canonical`), and they compare names by canonical equivalence. No such pair from the app is known. But the floor is there for the day the mapping above it is wrong (001), and here it would not have held.

The text has a strength of its own. `canonical` returns a path that does not exist as given, `/private` and all, while it strips `/private` from one that exists. So when a folder's directory is gone and lay inside a candidate that exists, only the bridge's text holds the overlap (#539).

**Decision.**
1. **Three verdicts.** The floor refuses when any of three verdicts finds the same directory, one inside the other, or one around the other. Its texts are unchanged. The text is asked first, so a pair that today's floor refuses gets the text it gets today.
   - *The text.* Today's comparison: cleaned, in lower case, equal or a boundary-aware prefix. Since this record, also in Unicode NFC.
   - *The resolved text.* Each path is resolved through its nearest existing directory. The part that exists is read back as the system names it. The part that does not exist yet (a new share's folder, a folder whose directory is gone) is appended as spelled. The result is then compared as the text is.
     - On Darwin the directory is opened, and its path is read back through the handle (`fcntl` with `F_GETPATH`). This reads that directory only.
     - Where that fails, and on every other system, the path is walked one element at a time (`filepath.EvalSymlinks`). This also reads each directory above it.
     - The two paths of a comparison are always resolved the same way: never one resolved and one as given, never one by the handle and one by the walk.
   - *The file number.* Each directory that a path's spelling names and that exists is compared by device and file number with the other path's directory, where that exists. This covers the path's own directory and the directories its spelling passes through, also for a path whose last part does not exist yet. The kernel follows every link on the way, and a volume that takes two names for one directory answers with one file number for both. A folder whose directory is gone has no file number, and its nearest parent is never taken in its place.
2. **A path that cannot be resolved.** A path whose directory does not exist is resolved through its nearest existing parent. A path that cannot be read gives no resolved form and no file number, and the text decides for it as before. Unreadable means permission refused, a loop of links, or a link that leads nowhere. Nothing is refused only because it is unreadable. A path that is not absolute is compared as text only, and the working directory is never read for it.
3. **The selected folder.** A direct subfolder of the selected folder is judged by where it leads (058), with the same resolution. Where the subfolder exists, the directory above where it leads must also be the selected folder by its file number.
4. **Nothing is stored.** The configured path stays as the app gave it. Nothing is written, recorded or migrated. The refusals are the texts of 001, 058 and 082.
5. **The lock.** The check runs under the bridge's lock, as the marker check of 063 does. For each configured folder it costs:
   - one lookup for each element of each path, to resolve it (on Darwin, one open of the nearest existing directory instead, where that answers);
   - one `stat` of each directory that the two spellings pass through, for the file numbers.

   No content is read.

**Why.** The floor holds whatever the layers above compute (001). A spelling that the system resolves is the same directory to the engine, so it must be the same directory to the floor. Each verdict covers what another cannot:
- the text judges paths whose directories are gone, and holds the `/private` case above;
- the resolved text judges a link anywhere in either path, and a folder whose directory is gone but is configured through a link that is still there;
- the file number holds where resolution is refused, and judges the names a volume folds beyond lower case and NFC.

Keeping the text is what makes the change refuse more and never less.

**Rejected alternatives.**
- *The resolved path alone.* `EvalSymlinks` keeps the spelling it is given, so `CAFÉ` stays `CAFÉ` on APFS, and a variant in case or normalization would pass. Where resolution is refused, nothing would remain.
- *The file number alone.* It cannot judge a folder whose directory is gone, nor where a new path that does not exist yet would lead. It also misses a link that leads from outside a folder into it.
- *A resolved path compared with one as given.* A path that exists and one that does not would then be compared in two forms. That is the gap in the Swift layers' keys (#539).
- *Failing closed on a path that cannot be read (039).* One folder in a container the app can no longer reach would then refuse every add and every accept, with no way out. The text still decides, so no decision rests on a default.
- *Storing the resolved path in the configuration.* It changes persisted state and the reconcile's mapping (003, 082), and it gains nothing.
- *Resolving in the Swift layers only.* That is the failure mode of 001.

**Not measured on an iPhone.**
- *Whether `F_GETPATH` or `EvalSymlinks` answers inside the app's sandbox* for a folder in another app's container. This is a device check before the next app release. If both are refused there, the floor still holds by the text and the file number:
  - one directory under two spellings, the names a volume folds included;
  - a folder inside or around another, where the deeper path's own spelling passes through the other folder's directory, through a link or not.

  If both are refused, the floor no longer holds:
  - a link that leads from outside a folder into it. The Swift layers hold this one while the link exists.
  - a folder whose directory is gone and that is configured through a link, against a new path at that directory's place. No layer holds this one then: the Swift layers compare a path that does not exist as given (#539).
- *Storage that a file provider manages, such as iCloud Drive:* how long the open and the lookups under the lock take there, and whether they answer.
- *Whether the iPhone's volume tells case apart (#540).* On a volume that does, lowercasing refuses more than it needs to, never less. NFC does the same on a volume that keeps two normalizations apart.

**Not covered.**
- The Swift layers keep their own keys (#539).
- The Hub and the desktop agent compare paths with `join.PathsOverlap` (`hub/join`).
- A link made, or a directory moved into place, between the check and the write.
- `SetFolderPath`'s no-op check stays textual. A second spelling of a folder's own directory reaches "the folder's own directory still exists" and is refused, as before.

**Links.** #441, #330, #539, #540; decisions 001, 003, 039, 058, 063, 082; `TestIssue441_…` in `go/bridge`; `Issue441LinkedPairShieldTests` in the app's tests.
