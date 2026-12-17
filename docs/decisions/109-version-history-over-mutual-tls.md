# 109 — Read the Hub's versions over mutual TLS and restore them on the iPhone

**Status.** Proposed, not built.

**Context.** #272 asks that the iPhone list and restore the versions the Hub keeps in `.stversions` (035). On Syncthing 1.30.0 and 2.2.0, `POST /rest/folder/versions` archives the current file before it looks up the version: a missing version deletes the note on every device. `GET` fails on one unreadable directory. Pairing leaves no secret, only the two Syncthing certificates (036).

**Decision.**

1. `vaultsync-hub` answers two read-only requests for a vault: its list of versions, and one version's bytes. It reads `.stversions` itself, reports what it cannot read as unreadable, never calls Syncthing's restore, and writes nothing into a vault.
2. Both requests use TLS 1.3 with their own ALPN name, on the local network only, like pairing. Each side presents its Syncthing certificate and derives the other's device ID from it; the Hub answers only devices it shares that vault with. Nothing new is stored; existing pairings work.
3. The iPhone shows a version, then restores it as an ordinary edit: a deleted note under its name, a version of an existing note as a new note beside it. Both are written without replacing anything (106), only into a vault that passes the check in the bridge, is not paused, and does not ignore the path. Nothing replaces the current note.
4. When `GET /v1/hub` announces no such capability, the app asks for a Hub update.

Rejected: requests as files in a synced folder, which work from anywhere but add an iPhone folder that must never be mistaken for a vault; the versions as a Syncthing folder, with that risk, where an unreadable version looks missing; a secret stored at pairing, which means pairing again; Syncthing's API key on the iPhone, which controls the whole Hub; replacing the current note, whose text the Hub would not reliably keep.

**Consequences.**

- Away from home, version history needs a VPN that gives the iPhone a private address.
- The list shows what Syncthing kept: of versions close together, the oldest (30 seconds apart in the first hour, an hour in the first day, then a day). A note deleted within 30 seconds of a change leaves its earlier text, not its last.
- Not measured on an iPhone: the handshake and the write on iCloud Drive.

**Links.** #272; syncthing/syncthing#10976; decisions 035, 036, 106.
