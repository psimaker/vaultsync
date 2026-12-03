# 100 — An answer from Syncthing's database conversion is never a success: the Hub's service waits through it, a question ends at once

**Context.** Syncthing 2.x converts a 1.x database at its first start (decision 090). From 5 s after the start until the conversion is done, a temporary server stands on the GUI port and answers every request — any path, any method — with HTTP 200, `text/plain`, the line `*** Database migration in progress ***` and the engine's log so far, which names folders and paths (`cmd/syncthing`, `migratingAPI`; seen with 2.1.7, #448). Before this record the REST client that the Hub, `vaultsync-hub pair` and the desktop agent share (`hub/syncthing`):

- read that answer as JSON. Every read failed with `decode …: invalid character '*'`. That was all the log of the Hub's service said: it waited its 120 s, ended, and was started again by Docker. A Hub moved to 2.x with 50,000 files on a slow machine ended five times in an 11-minute conversion, and three times in 7 min 55 s on Linux at 3 % of a CPU. `vaultsync-hub status` failed the same way after its 10 s;
- counted that answer as done for every write, because a write expects no body. Every flow reads before it writes, so a whole conversion only gave errors. But when a conversion began between a read and a write — Syncthing started again during a pairing — the device was registered and the vault created in name only, and the device was told that the vault was not found.

A config write that Syncthing made answers 200 with an empty body and no content type. This holds on 1.30.0 and 2.1.7 for every write the Hub and the agent send: adding and changing a device, adding a folder and putting it back whole, changing the options and the folder defaults, and removing a device.

**Decision.**

1. **The client tells the conversion apart.** An answer whose body begins with that line is `syncthing.ErrDatabaseMigration`, whatever its status, for every request. Its log never goes into an error. The error names the method and the API path, nothing from the answer.
2. **A write needs the answer of a write.** A write whose 2xx answer carries a non-empty `text/plain` body is `syncthing.ErrNotAWriteAnswer` and does not count as done. Its error names the status and the body's length, not its text. An empty answer, and a JSON one, stay a success. An error status stays an `APIError` as before. A vault creation that fails either way is a failed creation under decision 099 point 5: its directory goes only when Syncthing's folder list, read again, holds no such folder. During a conversion that read gets the conversion's answer too, so the directory stays.
3. **Who waits.**
   - `serve` and `init` wait through a conversion. They say once that Syncthing converts its database and that the Hub waits for it, note every 5 minutes how many minutes the Hub has waited, and say "Syncthing has finished converting its database." at the first answer from Syncthing itself, never when the conversion's answers merely stop. Their 120 s budget for reaching Syncthing counts from the last conversion answer.
   - The wait ends:
     - when Syncthing answers itself;
     - when the process is told to stop (`docker stop`);
     - after an hour of conversion. Then it ends with "syncthing was still converting its database after 1h0m0s; the Hub stops waiting, and started again it waits once more …", and Docker starts it again.
   - No line names a path or quotes Syncthing's log.
4. **Who asks once.** `status` and `vault` — and `pair` on a device, which keeps its own wording (#448's follow-up) — end at the first conversion answer, without waiting out their budget. `status` and `vault` say that Syncthing converts its database and to try again once its log says "Migration complete".

**Why.**

- Restarting the Hub's service neither speeds up nor mends a conversion. The service waits, so that its log says what is true and it serves seconds after the end.
- The hour bound is the setup link's own bound for a conversion it did not start (decision 090 point 6). That is five times the slowest conversion measured. An engine stuck while its temporary server answers then still leaves a line in the log every hour, and a process run by hand ends.
- A question at a terminal or from a script, such as setup's readiness loop, gets its answer at once.
- Writes fail closed: a write that counts as done although nothing was written registers a device and creates a vault in name only. The marker is Syncthing's wording, which a later release may change. Point 2 holds without the marker, and `TestE2EIssue448_ASuccessfulWriteAnswersWithAnEmptyBody` pins on real 1.30.0 and 2.1.7 what a write Syncthing made answers. If a release answers writes otherwise, that test fails before the client refuses them in use.

**Rejected.**

- **No bound for the service's wait.** An engine stuck forever would keep one silent process waiting for good.
- **A bound shorter than the slowest conversions.** It is today's restart loop at a longer interval.
- **Asking `/rest/noauth/health` to see the conversion.** It gives the same 200 and the same text.
- **Treating any `text/plain` answer as a failure, also for reads.** A read already fails to decode it, and an error status keeps its `APIError`.
- **Treating any non-empty answer to a write as not done.** A JSON answer is no sign that a write failed, and refusing it would stop every write if Syncthing ever confirmed one in JSON.
- **Retrying inside the client.** The callers decide whether to wait; a retry would hide the conversion from `status`.
- **Parsing the conversion's log for its progress.** It is Syncthing's wording, and it carries paths.

**Not covered.**

- A conversion that begins while the service already serves. Its requests fail with the conversion's error instead of counting as done, but the service does not go back into a wait.
- The helper (`notify/`), which has a client of its own. In #363 it retried with backoff and never restarted.
- The setup link's waits, which are decision 090's (point 6, #364). Its readiness loop asks `vaultsync-hub status`, and while Syncthing's health endpoint answers with the conversion's line a look is not one of its 45 tries. With this record `status` fails at once during a conversion instead of after its 10 s, and the loop goes on by Syncthing's answer: it follows the conversion for its hour as before.

**Links.** #448, #363, #364, #438; decisions 001, 062, 068, 090, 099; `hub/syncthing/client.go` (`ErrDatabaseMigration`, `ErrNotAWriteAnswer`), `hub/syncthing.go` (`waitForSyncthing`), `hub/main.go` (`connect`); `TestIssue448_*` in `hub` and `hub/syncthing`, and `TestE2EIssue448_ASuccessfulWriteAnswersWithAnEmptyBody`.
