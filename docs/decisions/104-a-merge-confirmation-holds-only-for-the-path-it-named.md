# 104 — A merge confirmation holds only for the path the question named

**Status.** Accepted.

**Context.** A share whose folder already holds files is accepted only after the user confirms the merge (007). The confirmation ran the accept again, which placed the share from the inputs of that moment and skipped the emptiness check for whatever folder it found. If another vault took the folder, a folder under the share's earlier name appeared, or another folder was selected while the question was open, the share was combined with a folder nobody was asked about. The check in the bridge took a Boolean and skipped its emptiness check for any path.

**Decision.**
1. The question keeps the literal path it named, and the confirmation sends that path.
2. The app places the share again and goes on only if the placement is that path. Otherwise nothing is accepted, one alert says so, and the share's row names the folder it would sync into now.
3. The check in the bridge takes a consented path instead of a Boolean. A consent for another path than the accept's is refused before anything is created, also for an empty or missing folder. Without a consent, a folder that holds files is refused, as before.
4. Recorded consent (006, 060) sends the target's own path; a confirmation, where there is one, is sent instead.
5. Both layers compare bytes: no case folding, no Unicode normalization, no link resolution. Swift compares UTF-8 bytes, because its `==` takes NFC and NFD for one string and Go's does not.

Rejected: judging the confirmed folder by its resolved path or inode, as the overlap check does (102). For consent, each verdict that finds one directory allows more, and a link or a case variant would count as confirmed. Rejected for now: an inode captured at the question, which would give a confirmation another shape than recorded consent.

**Consequences.**
- The binding holds when the accept is sent. It does not cover a folder replaced under the same name, or a link retargeted, between the question and the send, or between the send and the moment Syncthing starts in the folder. Nor does it cover a queued accept when it lands (#517).
- Another spelling of the same selected folder costs one more question.
- No persisted state changes.

**Links.** #552; decisions 006, 007, 060, 084, 102.
