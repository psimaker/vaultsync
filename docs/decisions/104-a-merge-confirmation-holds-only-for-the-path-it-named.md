# 104 — A merge confirmation holds only for the path the question named

**Status.** Accepted. Amends 007. Amended by 107.

**Context.** A share whose folder already holds files is accepted only after the user confirms the merge (007). The confirmation ran the accept again, placing the share anew and skipping the emptiness check for whatever folder it found. If another vault took the folder, a folder under the share's earlier name appeared, or the user gave VaultSync access to another folder while the question was open, the share was combined with a folder the question never named. The check in the bridge, given a Boolean, skipped that check for any path.

**Decision.**
1. The question keeps the literal path it named, and the confirmation sends that path.
2. The app places the share again and goes on only if the placement is that path. Otherwise nothing is accepted. A placement in another folder is reported by an alert and named in the share's row; a refused one shows only in the row.
3. The check in the bridge takes a consented path instead of a Boolean. A consent for another path than the accept's is refused before anything is created, also for an empty or missing folder. Without a consent, a folder that holds files is refused, as before.
4. Recorded consent (006, 060) sends the target's own path; a confirmation's path wins over it.
5. Both layers compare bytes: no case folding, Unicode normalization or link resolution. Swift compares UTF-8 bytes, because its `==` equates NFC and NFD and Go's does not.

Rejected: judging the confirmed folder by its resolved path or inode, as the overlap check does (102). For consent, each verdict that finds one directory allows more, and a link or a case variant would count as confirmed. Rejected for now: an inode captured at the question, which would give a confirmation another shape than recorded consent.

**Consequences.**
- The binding is to the path, not to what lies there: a folder replaced under the same name, or a link pointed elsewhere, between the question and the yes is combined with the share without a new question. Since #517 a queued accept is refused if its folder was replaced after the bridge checked it (107).
- Another spelling of the folder you gave VaultSync access to costs one more question.
- No persisted state changes.

**Links.** #552; decisions 006, 007, 060, 084, 102, 107.
