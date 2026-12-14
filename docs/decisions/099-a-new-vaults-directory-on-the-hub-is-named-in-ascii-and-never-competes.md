# 099 — A new vault's directory on the Hub is named in ASCII, and two names never compete for one

**Status.** Accepted. Amends 037.

**Context.** The Hub makes a new vault's directory under its vaults root from the vault's name (`slugify`, decision 037 (1)): ASCII letters and digits in lower case, ä, ö, ü and ß folded, hyphens between words, everything else dropped. #438 found:
- A name with nothing left, such as 笔记, Заметки, Σημειώσεις or ノート, was refused as having "no letters or digits": from a paired device (`vaultsync pair --create`, the menu-bar app, which starts a vault under its folder's name, `vaultsync-hub pair --create`), from `vaultsync-hub vault create`, and at `vaultsync-hub pair`'s own prompt.
- Two names with one slug compete for one directory: 笔记 2026 gets `2026`, and 日记 2026 is then refused as overlapping it; so is `Work 2024` beside `Work (2024)`.

**Decision.**
1. **What a name needs.** Not empty, at most 64 characters (089), and at least one letter or digit, in any script (`checkVaultName`; Go's `unicode.IsLetter` and `unicode.IsDigit`). The four Hangul fillers (U+115F, U+1160, U+3164, U+FFA0), letters to Unicode that draw nothing, do not count: a short list of letters that show nothing, not a rule for every invisible character, which stays 089's. A name without one (`..`, `-----`, `!!!`, 📚, a filler alone) is refused as "vault name needs at least one letter or digit". `vaultsync-hub pair` checks a typed name by the same rule before it sends it. What a label keeps is 089's; the label is the name, as before.
2. **Which directory** (`vaultDir`), for a new vault only:
   - the slug, where the name has one and no configured folder's path overlaps it — as before;
   - a slug that is taken: the slug, a hyphen and the first six characters of the new folder ID's random part (`work-2024-3fa91c` beside `work-2024`);
   - that taken too, or a name without a slug: the folder ID (`vs-3fa91c27d0be`).

   Taken means overlapping a configured folder's path (001). The overlap check runs on whatever comes out, and a directory that holds files but is no vault is still refused with the way to adopt it (007, 037 (2)).
3. **`vault adopt`** takes only the directory named by the slug, never another one. A name without a slug is refused ("vault adopt takes the directory named after the vault in letters a to z and digits, and this name gives none"); a taken slug is refused as overlapping, as before.
4. **Existing vaults.** No directory is computed for a vault that exists; a folder's path is set once and never changes (003, 037 (3)).
5. **A failed creation leaves no directory it made, where nothing uses it.** The call makes the directory's last element with `os.Mkdir`, so it knows whether it made it; a directory that is there already, also one another call made after this call looked, is reused and never removed. When adding the folder fails in any way, the call reads Syncthing's folder list again and removes the directory only if this call made it, the read succeeds, and the list holds no folder with the new ID; it removes it with `rmdir` (`syscall.Rmdir`), which removes an empty directory and nothing else. In every other case the directory stays: the read fails, the folder is in the list, the call did not make the directory, or it holds anything.

**Why.**
- *Never the name's own letters.* A directory named in them is #320's class of trouble on a file system: characters that hide (format characters, joiners) or that one system normalises and another does not, names that fold to one on a case-insensitive share, and a byte limit (255) that 64 characters of a four-byte script exceed. A label is cleaned only with #320's Hub part. ASCII letters, digits and hyphens are the same on every file system, in every shell and in every backup tool.
- *Readable where it can be.* A person who hosts a Hub looks into `vaults/`. The slug says which vault a directory is; beside it, `work-2024-3fa91c` says which name it came from and leads to the vault's ID in `vault list`. A name without a slug gets the ID, which is random, never user text, and printed beside the label by `vault list`.
- *Six characters* are 24 random bits: a second clash needs a configured folder at exactly that name, and then the whole ID is taken.
- *Taken is a vault's path only.* A directory with files that is no vault is the operator's to adopt or not (007); a fallback beside it would hide it behind a new, empty vault of the same name.
- *Adopt never falls back*, because it means a directory its operator put there; a fallback would make an empty vault and report it ready.
- *The removal.* A fallback directory is new on every attempt, so the directories of failed attempts would pile up. How the attempt failed proves nothing about the folder: Syncthing answers 500 when saving its configuration fails after it took the folder, and a lost answer says nothing. Its folder list does: a folder that is not in it uses no directory. A failed read proves nothing, so the directory stays. `os.Mkdir` tells a directory this call made from one another call made in the meantime, which that call's vault may be about to use. This is a named, bounded exception to 037 (3), beside 094's; no file and no folder is ever removed by it.
- *Builds with and without this keep working with each other.* Nothing on the wire changes, and no device sees the Hub's path (`pairing.VaultInfo` carries the ID, the label, a count and the devices). A released VaultSync for Mac and Linux sends the name with `--create`: a Hub with this creates it, an older Hub refuses it as before. A released `vaultsync-hub pair` still refuses such a name at its own prompt; with `--vault NAME --create` it sends it. A new `vaultsync-hub pair` against an older Hub prints that Hub's refusal. VaultSync on iPhone starts no vault on a Hub and names its own folder by the label.

**Rejected alternatives.**
- *The name's own letters as the directory:* see Why.
- *Transliteration* (笔记 → `biji`): a table per script, ambiguous for some (the readings of Japanese kanji), and a new dependency.
- *Punycode or percent-encoding of the name:* ASCII, but unreadable, and a 64-character name can pass 255 bytes.
- *A number after a taken slug* (`work-2024-2`): it says no more than six characters of the ID, and after a vault is removed from Syncthing its directory stays (037 (3)), so a number would no longer lead to one vault.
- *The ID for every new vault:* a directory that tells the person who looks into `vaults/` nothing.
- *Dropping the letter-or-digit rule:* what a name may hold is #320's (089); names without a letter or digit were refused before, and no released device has met such a label from a Hub.
- *Leaving the directory of a refused attempt,* as before: with fallback names they pile up. *Removing it with `os.Remove` or `os.RemoveAll`:* the first removes a file that took the directory's place, the second removes content.

**Not covered.**
- Two creations at the same moment, which can choose one directory (#534). The removal does not make it worse: the call that did not make the directory never removes it.
- A name cleaned before the vault is created (089 point 6, #320's Hub part).
- A directory chosen by the operator for `vault adopt`.
- A folder an operator made by hand whose path differs from a slug only in case, on a case-insensitive file system.

**Links.** #438, #320; decisions 001, 003, 007, 037, 089, 094; `hub/provision.go` (`checkVaultName`, `invisibleLetter`, `slugify`, `vaultDir`, `createVault`, `mkdirVault`), `hub/main.go` (`chooseVault`); `TestIssue438_…` in `hub/issue438_test.go`, `TestSlugify`.
