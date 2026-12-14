# 100 — An answer from Syncthing's database migration is never a success: the Hub's service waits through it, a question ends at once

**Status.** Accepted.

**Context.** When Syncthing's database takes longer than 5 s to open at a start, a temporary server stands on the GUI port until it is open. It answers every request — any path, any method — with HTTP 200, `text/plain`, the line `*** Database migration in progress ***` and the engine's log so far, which names folders and paths (`cmd/syncthing`, `migratingAPI`). Two starts bring it:

- **2.x converting a 1.x database** at its first start (decision 090). Measured with 2.1.7 (#448), it takes minutes on a large vault. Its log ends with "Migration complete".
- **A 2.x opening a database that an update changed:** a schema migration, or folder databases that are slow to open. This was read in the source (2.x `cmd/syncthing/main.go`, `internal/db/sqlite`), not measured. Its log says "Applying database migration" and never "Migration complete".

The temporary server speaks plain HTTP on the GUI address, also where the GUI has TLS.

Before this record, the REST client that the Hub, `vaultsync-hub pair` and the desktop agent share (`hub/syncthing`) did two things wrong:

- **It read that answer as JSON.** Every read failed with `decode …: invalid character '*'`, and that was all the log of the Hub's service said. The service waited its 120 s, ended, and Docker started it again.
  - A Hub moved to 2.x with 50,000 files on a slow machine ended five times in an 11-minute conversion.
  - The same Hub on Linux at 3 % of a CPU ended three times in 7 min 55 s.
  - `vaultsync-hub status` failed the same way after its 10 s.
- **It counted that answer as done for every write,** because a write expects no body. Every flow reads before it writes, so a whole migration only gave errors. But a migration could begin between a read and a write, when Syncthing was started again during a pairing. Then the device was registered and the vault created in name only, and the device was told that the vault was not found.

A config write that Syncthing made answers 200 with an empty body and no content type. That holds for every write the Hub and the desktop agent send: adding and changing a device, adding a folder and putting it back whole, changing the options and the folder defaults. Where this was measured is below.

**Decision.**

1. **The client tells the migration apart.**
   - An answer whose body begins with that line is `syncthing.ErrDatabaseMigration`, for every request and whatever its status.
   - Its log never goes into an error.
   - The error names the method and the route: the API path without its query and without a device or folder ID, so that a paired device, which shows the first 300 bytes of an error (decision 062), always gets the advice at its end. It carries nothing from the answer.
2. **A write needs the answer of a write.**
   - A write whose 2xx answer carries a non-empty `text/plain` body is `syncthing.ErrNotAWriteAnswer`, and it does not count as done.
   - Its error names the status and the answer's first line, so that the log shows at once what answered. Only printable characters of that line are kept, it is cut at 48 bytes, and nothing past it is carried.
   - An empty answer and a JSON answer stay a success. An error status stays an `APIError`, as before.
   - A vault creation that fails either way is a failed creation under decision 099 point 5: its directory goes only when Syncthing's folder list, read again, holds no such folder. During a migration that read fails too, so the directory stays.
3. **Who waits: `serve` and `init`.** They wait through a migration.
   - They say once that Syncthing is migrating its database after an update and does not answer yet, that from 1.x this can take long, and that the Hub waits.
   - Every 5 minutes they note how many minutes the Hub has waited.
   - They say "Syncthing answers again: its database migration is done." at the first answer from Syncthing itself, never when the migration's answers merely stop.
   - Their 120 s budget for reaching Syncthing counts from the last migration answer.
   - The wait ends when Syncthing answers itself, or when the process is told to stop (`docker stop`). It also ends an hour after the first migration answer, gaps included: it then ends with a line that says so, and Docker starts it again.
   - No line names a path or quotes Syncthing's log. None names a log line to wait for, because only one kind of migration prints it.
4. **Who asks once: `status`, `vault` and `vaultsync-hub pair`.** They end at the first migration answer, without waiting out their budget.
   - They say that Syncthing is migrating its database after an update and does not answer yet, that from 1.x this can take long, and to try again once it answers.
   - `pair` says this of the Syncthing on its own computer, instead of saying that none runs there.
   - `vaultsync-hub device remove` (decision 094) asks once too, and removes nothing.
   - A paired device is told the same, in the line of the step that met the migration. The steps are decision 097's: the folder list is read first, the pairing is recorded next, then the device is registered, and the vault is created and shared. The line says what exists by then, then the migration.
   - The code stays valid, and pairing again once Syncthing answers ends cleanly.

**Why.**

- **Restarting the Hub's service neither speeds up nor mends a migration.** The service waits, so that its log says what is true and it serves seconds after the end.
- **The hour bound** is the setup link's own bound for a conversion it did not start (decision 090 point 6). That is five times the slowest conversion measured. An engine stuck while its temporary server answers then still leaves a line in the log every hour, and a process run by hand ends.
- **A question gets its answer at once,** whether it comes from a terminal or from a script such as setup's readiness loop.
- **"Migrating", not "converting to 2.x", and no "wait for `Migration complete`".** The same answer comes during a 2.x update's migration, where that line never comes. The advice that holds for both kinds is to try again once Syncthing answers.
- **Writes fail closed.** A write that counts as done although nothing was written registers a device and creates a vault in name only.
  - The marker is Syncthing's wording, which a later release may change. Point 2 holds without the marker, as long as the answer stays `text/plain`.
  - The first line in the error makes a refusal from anything else readable in the log at once: another program on the port, or a release that answers writes otherwise. The rest of the body is the part that carries paths.

**What is measured where.**

- **The answers of real writes** are pinned by `TestE2EIssue448_ASuccessfulWriteAnswersWithAnEmptyBody`.
  - CI's **Hub Syncthing E2E** runs it on the fork's own engine, built from `go/_syncthing_patched`, in a job that does not block a merge.
  - On stock Syncthing it ran locally: 1.30.0 and 2.1.7, on Linux (x86_64, Go 1.26.11), on 2026-12-03, at this change's commits `b7ec81d` and `7a26ef5` and at the commit it merged with, using `VAULTSYNC_HUB_SYNCTHING_BIN=<the stock binary> go test . -run '^TestE2E' -count=1` in `hub/`.
- **The merge-blocking Desktop Syncthing E2E** runs stock 2.2.0 and 2.1.6. It covers the writes the desktop agent sends through this client: adding and changing a device, and adding a folder. It does not cover the options, the folder defaults, or putting a folder back.
- **The migration's answer itself** is pinned only against a simulated Syncthing in the tests: its line, its `text/plain` content type, and that it comes on every path and method. No CI job meets the real answer, because the Hub E2E's database opens in less than 5 s.
- **A 1.x conversion on stock 2.1.7 was run by hand on 2026-12-03,** with the Hub built from this change. A Hub home of 50,000 notes on 1.30.0 was moved to 2.1.7, held to 3 % of a CPU; that was done once directly and once in Docker with the Hub's image. The service waited through 6 min 56 s and 7 min 10 s, and was never restarted.

**Rejected.**

- **No bound for the service's wait.** An engine stuck forever would keep one silent process waiting for good.
- **A bound shorter than the slowest conversions.** That is today's restart loop at a longer interval.
- **Asking `/rest/noauth/health` to see the migration.** It gives the same 200 and the same text.
- **Treating any `text/plain` answer as a failure, also for reads.** A read already fails to decode it, and an error status keeps its `APIError`.
- **Treating any non-empty answer to a write as not done.** A JSON answer is no sign that a write failed. Refusing it would stop every write if Syncthing ever confirmed one in JSON.
- **Retrying inside the client.** The callers decide whether to wait, and a retry would hide the migration from `status`.
- **Parsing the migration's log for its progress.** It is Syncthing's wording, it differs by kind, and it carries paths.

**Not covered.**

- **A migration that begins while the service already serves.** Its requests fail with the migration's error instead of counting as done, but the service does not go back into a wait.
- **A later Syncthing that answers a write with text.** That would be refused like the migration's answer. The Hub's start would end at setting its options, and Docker would start it again, until a Hub release. The test above shows this on that release if it is run there. The refusal's line carries the answer's first line, so the log says at once what answered.
- **A changed marker.** Reads would fall back to the decode error, and the service to its restarts. Writes stay refused while the answer is `text/plain`. If the content type changes too, a write that the migration's server answers counts as done again. A new Syncthing is checked by a migration run by hand, as above.
- **A GUI with TLS.** The temporary server speaks plain HTTP, so the client gets a transport error instead of the migration's error.
  - `serve` on a Hub installed by hand with a TLS GUI keeps its 120 s budget and Docker's restarts.
  - `pair` on a device with such a GUI says no Syncthing runs.
  - The Hub of the compose stack asks plain HTTP on loopback and is not affected.
- **The hour bound counts from the first migration answer, gaps included.** A migration that starts over after an engine restart near the hour costs one more restart.
- **A vault name that needs a `vs-…` directory** (decision 099) leaves one empty directory per attempt that meets a migration. The read after the failure fails, so the directory stays, and the next attempt gets a new ID. A name with a slug reuses its one directory.
- **The helper (`notify/`),** which has a client of its own. In #363 it retried with backoff and never restarted.
- **The setup link's waits,** which are decision 090's (point 6, #364). Its readiness loop asks `vaultsync-hub status`. While Syncthing's health endpoint answers with the migration's line, a look is not one of its 45 tries. With this record `status` fails at once during a migration instead of after its 10 s, and the loop goes on by Syncthing's answer, so it follows the migration for its hour as before.

**Links.** #448, #363, #364, #438, #490; decisions 001, 062, 068, 090, 097, 099; `hub/syncthing/client.go` (`ErrDatabaseMigration`, `ErrNotAWriteAnswer`, `route`, `firstLine`), `hub/syncthing.go` (`waitForSyncthing`), `hub/main.go` (`connect`, `cmdPair`); `TestIssue448_*` in `hub` and `hub/syncthing`, and `TestE2EIssue448_ASuccessfulWriteAnswersWithAnEmptyBody`.
