# Architecture

VaultSync embeds Syncthing's Go reference implementation as an iOS library via gomobile — no reimplementation of the protocol in Swift, and guaranteed wire compatibility.

```
┌─────────────────────────────────┐
│         SwiftUI Frontend        │   iOS-native UI, Swift 6
├─────────────────────────────────┤
│       Swift ↔ Go Bridge         │   thin API via gomobile
│                                 │   → exported as .xcframework
├─────────────────────────────────┤
│        syncthing/lib (Go)       │   protocol, discovery, sync
└─────────────────────────────────┘
              ↕ filesystem
┌─────────────────────────────────┐
│    Obsidian Vault (direct)      │   Obsidian's iOS sandbox
└─────────────────────────────────┘
```

## 🔄 Sync strategy

- **Foreground** — Syncthing runs unrestricted and syncs continuously. On iOS it runs no filesystem watcher (decision 110): VaultSync rescans every vault when it returns after five seconds or more away and on request (pull to refresh, the widget, the sync link), and each vault is rescanned about once a minute.
- **Background** — `BGAppRefreshTask` (requested ~15 min out; iOS decides the actual timing) + `BGProcessingTask` (overnight catch-up: multi-minute budget while charging with network) + `BGContinuedProcessingTask` (iOS 26+, longer runtime for user-initiated tasks). A ~30s grace window after backgrounding lets in-flight work finish. Who owns the engine between the scene and a background run is one claimed state (`SyncLifecycleState`): a background stop is claimed before it runs, adoption is refused meanwhile, and a manager without the claim never restarts a stopped engine (decision 040).
- **Background Sync (VaultSync Plus)** — optional. After a change on the server, the notification helper asks the relay to send an APNs silent push; VaultSync syncs in the background once iOS delivers it. iOS decides whether and when the app runs. See [relay-spec.md](relay-spec.md).

VaultSync is intentionally **asymmetric**:

| Direction | Path |
|---|---|
| **Server → iPhone** | `vaultsync-notify` spots outgoing changes → the relay sends a silent push → VaultSync wakes once iOS delivers it and pulls. |
| **iPhone → Server** | iOS doesn't guarantee timely background execution for local edits. The reliable path is to open VaultSync and let embedded Syncthing run in the foreground — a [Shortcuts automation](instant-upload.md) can do that automatically whenever you leave Obsidian. |

Background Sync speeds up `server → iPhone` only. It does not make background sync symmetric, and iOS decides when a wake-up arrives.

### Relay and sync proof hierarchy

VaultSync models proof as independent fields, never as one derived “sync
succeeded” flag:

| Proof | Scope | What can set it |
|---|---|---|
| StoreKit entitlement verified locally | App subscription | A current `.verified` StoreKit transaction |
| Relay provisioning confirmed | Homeserver Device ID | A successful, entitlement-backed v1 provision response |
| Relay backend reachable | Relay endpoint | A successful health request |
| Relay observed a v1 trigger | Homeserver Device ID | A consistent v1 status response |
| Silent push received locally | This iPhone, unattributed | The iOS remote-notification delegate |
| Background sync started | This iPhone, unattributed | Entry into the silent-push sync path |
| Local data progress observed | Background run, or one eligible server/folder check | A fresh, successful incoming file application (`ItemFinished`) |
| Upload observed | Exact app/helper/homeserver/folder/operation correlation | Only an explicit foreground check can accept the exact paired-helper attestation for its active request/query. |
| Download observed | Exact controlled response correlation | Only the same active operation can set it: after an accepted upload, the authorized helper response must pass a fresh post-authorization cursor/wall-clock/generation `ItemFinished` gate plus complete validation. A helper response or synchronized file alone cannot set it. |
| Full roundtrip confirmed | One matching upload-then-download correlation | Only the same active operation can derive it, from exactly its accepted upload then accepted download. It is a scoped propagation claim, never global sync health or future delivery. |

None automatically implies the next. Relay reachability is not a trigger;
trigger observation is not APNs delivery; push receipt is not background start;
engine reachability, scans, index updates, `idle`, and 100% completion are not
local data progress. A successful incoming file application proves that this
iPhone applied a file change, but not that network bytes moved, which peer
supplied every block, or that the check caused the change. Upload and controlled
download are separate, explicitly initiated Decision 024 fields; download can
derive only after an accepted upload inside the same active operation, and the
causal roundtrip derives only inside that same
operation from exactly those two acceptances.

Server snapshots contain only entitlement, provisioning, backend, and
per-homeserver relay observation. The v1 push contains no homeserver/folder
identifier, so push receipt, background start, and organic background progress
remain explicitly iPhone-wide and must not mark server A or B. Only the manual
check can scope fresh local evidence to one folder and its sole configured peer.

#### Manual synchronization-path check

Relay Diagnostics exposes the passive-check entry point. An explicit tap takes a current
subscription-local event cursor, nanosecond production-time boundary, and engine
generation, then observes at most five times with 2/4/8/12-second delays. Results
are kept in memory per unique server/folder pair. Only an unpaused `sendreceive`
or `receiveonly` folder with one known, connected, unpaused peer is eligible;
offline peers, send-only or encrypted folders, and ambiguous multi-peer folders
remain unavailable or unsupported. One successful folder never upgrades another.

Evidence must be newer than both the check start and its baseline cursor, and an
engine-generation change interrupts the check rather than reusing events. The
result becomes stale after 15 minutes. Cancellation, leaving Diagnostics, or an
inactive app lifecycle ends polling and releases the single-flight lease before a
retry. The check is passive: it creates no probe artifact, performs no rescan or
write, changes no folder or device mapping, persists no check identifier/result,
and never runs during onboarding, app launch, a silent push, or ordinary
background sync.

Ignore rules, missing paths, an event-buffer overflow, or a runtime folder error
can prevent an observation and therefore end conservatively as incomplete; they
never create a false success. It remains separate from the explicit controlled
operation below and cannot populate that operation's evidence. Relay v1 is
unchanged.

#### Opt-in correlated-roundtrip helper runtime — upload and controlled download

[Decisions 021–024](decisions/021-capability-negotiated-helper-contract-for-correlated-roundtrip-proof.md)
define the proof and rollout boundaries. Helper 2.0.3 is published and its
immutable digest plus upgrade, downgrade, and forward-recovery path are
verified. VaultSync 2.0.0 shipped the app-side explicit
capability, pairing, credential-lifecycle, and namespace-authorization control
plane plus the explicit foreground upload operation, the controlled download
that follows it, and the causal roundtrip derived from the two. Product upload
is implemented to the exact signed-attestation boundary, controlled download to
the exact fresh-apply response boundary, and the causal roundtrip derives
solely from those two acceptances of one operation.

One upload operation begins only after a user tap and a second localized
confirmation. The app rechecks the exact current capability, pairing and
namespace authorization, settled `sendreceive` folder, one designated connected
unpaused peer, engine generation, path overlap, Syncthing ignore behavior, and
empty operation slot. It never discovers or configures a peer, share, folder,
namespace, trust decision, or ignore. A failed preflight creates nothing.

The app generates a fresh operation ID, two nonces, and exactly 256 random
request bytes in memory; signs Decision 024 types 3 and 4; exclusively creates
the exact request beneath the already authorized installation; and rescans only
the selected folder. It sends one byte-identical signed query on the fixed eight
poll schedule. Only an exact type-5 response from the TLS-pinned paired helper,
with every key, epoch, binding, operation, digest, nonce, signature, and clock
gate valid for the still-active tuple, sets `upload observed`. HTTP status,
request creation, rescan, index/idle/completion state, timestamps, and a
synchronized attestation copy cannot do so. Cancellation, view exit, refresh,
app/engine restart, target or credential change, timeout, and conflict are
terminal; late responses never upgrade them.

After upload acceptance the same operation captures a fresh event-cursor,
wall-clock, and engine-generation baseline, sends one signed type-6 response
authorization over the pinned endpoint, and watches only the exact expected
response path. A fresh successful local apply plus complete type-7 signature,
binding, digest, nonce, payload, and TTL validation sets `download observed`.
A response predating the baseline or authorization, an engine restart, a
changed binding, or any validation failure cannot set it; an invalid file at
the exact path ends the operation as a conflict. Every terminal outcome after
upload keeps the upload field visible as a partial result. When the same
operation's upload and download acceptances both complete, the causal
roundtrip derives in that acceptance from exactly this chain; it claims
scoped propagation for one operation, never global health, future delivery,
byte counts, or a direct peer.

The runtime is gated by an operator-authored read-only configuration plus a
separate writable state directory. If either is absent, existing helpers retain
their exact Trigger-v1 behavior and create no diagnostics credential, listener,
namespace, mapping, artifact, trust, or network request. The ordinary helper
installers and Compose configuration do not activate it.

When explicitly enabled, one TLS-1.3-only listener exposes exact fixed POST
paths for pairing (decision 022), namespace enablement and authorization
(decision 023), and capability, upload attestation, response authorization, and
cleanup (decision 024). A QR supplies the
one-time HMAC secret, helper public key, and P-256 SPKI pin; deterministic CBOR
and Ed25519 application signatures remain authoritative. Paths, identifiers,
keys, pins, bindings, nonces, bodies, and artifacts stay out of URLs and logs.
Every request has fixed body/time/rate limits and fails closed on unknown fields,
versions, suites, keys, epochs, signatures, replays, or tuple changes.

The helper state store keeps separate signing/TLS keys, opaque bindings,
authorized app public keys, lifecycle state, revocations, and stable local
folder-to-mount mappings. App-key, helper-key, and TLS-pin transitions remain
operation-unavailable until a capability query authenticated under the exact
committed proposed state succeeds. Helper rotation appends a dual-signed
namespace manifest; app/helper rotation then requires a new dual-signed
immutable authorization epoch before any operation can resume. Loss or suspected
compromise requires explicit re-pairing, never trust transfer.
A shared helper-key or TLS-pin transition does not return signed capability
success to an early installation while another required installation is still
unconfirmed; it remains unavailable until the global commit is durable, then an
exact retry recovers.
All diagnostics protocol, operator, namespace, startup-reconciliation, and
admin mutations share a protected cross-process lock. This prevents a separate
`docker exec` process from rotating or revoking credentials between a runtime
state check, an immutable namespace append, and the corresponding atomic state
update.

Namespace creation remains a distinct local operator mutation. A signed app
enablement is necessary but insufficient: a one-shot Linux installer rechecks
the exact local Syncthing folder, `.stfolder`, canonical path, expanded ignore
rules, bindings, signatures, and collision state, then creates the one visible
`VaultSync Diagnostics` child. The host source device/inode captured before the
bind must match inside that one-shot container before any creation. Normal
runtime receives only the exact child, opens it by descriptor, and rechecks
inode, device, mount identity, ownership, mode, link count, allocation, fixed
layout, and immutable chains. It also verifies an ephemeral SHA-256 deployment
binding over the folder ID, Syncthing's canonical path, fixed alias, and opened
namespace device/inode; the raw host path is not persisted or logged. Network
input cannot select a path. Capability and every operation pin the local Device
ID before and after re-reading the exact folder mode/pause state and
Syncthing-expanded ignore patterns; a reported ignore-parser error fails closed.
Folder and ignore responses are bounded by fixed byte, entry-count, and
pattern-length ceilings before matching.
The supported package permits only an exact
loopback HTTP Syncthing API endpoint. Syncthing, relay, and operator HTTP clients
reject redirects. The helper never edits configuration, ignores, discovery,
shares, peers, or trust.

Crash recovery is forward-only. An exact authorization message may be retried
after both its immutable file and credential update became durable, including
after its original signed expiry because that branch cannot create or advance
state. If root creation and its protected root record completed before the local
mount config was written, a repeated explicit installer command can resume only
that same root after rechecking the current helper key/epoch, active folder
authorization, root digest/signature/layout, parent device/inode, Syncthing
Device/folder, and ignores. Recovery mode creates nothing and never adopts an
unregistered root; helper/TLS rotation is blocked while a registered root lacks
authorization.

Each app installation pairs separately and receives an independent stable
installation binding. It can join an existing authenticated namespace only with
its own signed authorization; no trust or identity is inherited and no second
namespace is created. Revocation preserves that installation's immutable signed
history. A later namespace-wide helper manifest can advance for another active
installation without rewriting revoked records, but that active installation
must append a fresh authorization epoch before runtime operations resume. The
manifest append itself requires every affected namespace to pass the pinned
Device ID, folder/ignore, root, and deployment-mount preflight first.

Only rootful Docker Engine on an explicitly confirmed standard Linux host is a
supported diagnostics package. The container uses an immutable image content
ID, read-only root, dropped capabilities, `no-new-privileges`, read-only config
with exact private mode and single-link identity, read-only exact `config.xml`,
an exact non-root config-owner UID/GID, separate state, and one exact namespace
host bind. The installer displays the exact namespace path and requires separate
acknowledgement of path and retained copies before creation. Named volumes and
their backing paths, rootless Docker, remote/NAS/FUSE storage,
remote Docker daemons/contexts, non-Unix Docker endpoints, Docker Desktop, WSL,
systemd binaries, macOS, and Windows remain unsupported.
The runtime itself rejects non-Linux activation rather than exposing a partial
listener on an unsupported binary. Upgrade and downgrade preserve credentials,
namespace, mappings, backups, versions, conflict copies, and tombstones; an old
helper yields capability unavailable and never a weaker success.

The helper can reconstruct an exact authorized runtime session and process the
roundtrip messages of decision 024. Of those paths the released app calls
capability, upload attestation, and response authorization, never cleanup;
signatures establish only authorship and causal bindings—not transport route,
exact network bytes, direct peer, block provenance, future delivery, or global
sync health. The
fresh post-authorization cursor/wall-clock/generation/`ItemFinished` download
gate is part of the released flow and is covered by injected event streams plus
byte-exact artifacts from isolated local Syncthing instances. Cleanup remains
evidence-orthogonal.
[Decisions 021–024](decisions/021-capability-negotiated-helper-contract-for-correlated-roundtrip-proof.md)
set its scope, compatibility, persistence, consent, and rollback rules.

### Connection paths & iOS network privacy

How peers are reached, fastest first:

1. **Direct LAN (TCP/QUIC to a private address)** — requires the iOS *Local
   Network* permission (`NSLocalNetworkUsageDescription`, prompt shown on first
   LAN dial); without it iOS silently blocks LAN dials — peers reachable over a
   direct WAN path (2) still connect directly, only the rest fall back to a
   relay (3).
2. **Direct WAN (TCP/QUIC)** — depends on the peer's NAT/port-mapping.
3. **Syncthing relays** — slowest; the fallback when 1–2 fail.

A peer's LAN addresses reach the app in three ways:

- **Local discovery** — the engine announces itself on the local network and
  listens for its peers' announcements (IPv4 broadcast and IPv6 multicast,
  port 21027, every 30 seconds), so a peer on the same Wi-Fi is found without
  any server. On iOS this needs the restricted
  `com.apple.developer.networking.multicast` entitlement, which Apple grants
  on request: VaultSync has it and ships it since 1.7.1
  (`ios/VaultSync/VaultSync.entitlements`, `ios/project.yml`). Like the LAN
  dial, it works only with the Local Network permission.
- **Global discovery** — the engine announces its LAN addresses to the global
  discovery servers along with its public ones (`announceLANAddresses`), so a
  lookup of a peer returns its LAN addresses too.
- **Address cache** — after a connection succeeds, the bridge caches the
  dialed address in the device's config (`addresscache.go`), so the next cold
  start dials it immediately without waiting for discovery.

The bridge turns local discovery, global discovery and the announcement of LAN
addresses on at every engine start (`StartSyncthing` in
`go/bridge/syncthing.go`).

## 🌉 Go bridge (`go/bridge/`)

Minimal API exported via gomobile. Only primitives + `string` + `[]byte` cross the bridge; complex data is JSON-serialized (read accessors are named `Get…JSON`). QR scanning and conflict diffs are produced on the iOS side, not via the bridge.

<details>
<summary>Key exports</summary>

- **Lifecycle:** `StartSyncthing`, `StopSyncthing`, `IsRunning`, `EngineExitReason` — liveness follows the engine supervisor; every lifecycle wait has a deadline and a timeout comes back as the error string (decision 038); a stop returns only once the last configuration change is on disk (decision 075), and every change the bridge makes is written as soon as the engine has taken it, before the bridge waits for the engine's services (decision 096)
- **Identity:** `DeviceID`
- **Devices:** `AddDevice`, `RemoveDevice`, `RenameDevice`, `GetDevicesJSON` — every peer is pinned to one connection (`numConnections = 1`, migrated on start; decision 042)
- **Folders:** `AddFolder`, `RemoveFolder`, `RescanFolder`, `GetFoldersJSON`, `ShareFolderWithDevice`, `UnshareFolderFromDevice`
- **Status & config:** `GetFolderStatusJSON`, `GetConnectionsJSON`, `GetConfigJSON`, `SetDiscoveryEnabled`
- **Pending shares:** `GetPendingFoldersJSON` (a stopped engine or a failed read answers `{"error": …}`, never an empty list — decision 039), `AcceptPendingFolder`
- **Conflicts:** `GetConflictFilesJSON`, `ResolveConflict`, `KeepBothConflict`, `ReadFileContent`, `RemoveConflictFilesForOriginal`
- **Filters:** `GetFolderIgnores` (a failed read answers `{"error": …}`, never an empty list — decision 039), `SetFolderIgnores`, `ScanFolderForKnownPatterns`
- **Events:** `GetEventsSince`, `EventStreamGeneration`
</details>

## 📱 iOS app structure (`ios/VaultSync/`)

| Group | Contents |
|---|---|
| `App/` | `VaultSyncApp` entry point, `AppDelegate` (push + background tasks) |
| `Models/` | data types (`SyncEventItem`, `IgnorePreset`, `RelayProvisionStatus`, …) |
| `ViewModels/` | `SetupChecklistViewModel` |
| `Views/` | SwiftUI views (Content, Onboarding, VaultSync Plus, Relay Diagnostics, Sync Issues, Conflicts, QR scanner, …) |
| `Services/` | `SyncBridgeService`, `SyncthingManager`, `BackgroundSyncService`, `RelayService`, `KeychainService`, `SubscriptionManager`, `TipJarManager`, `BookmarkService`, `VaultManager`, `SyncHistoryStore` |
| `Resources/` · `*.lproj/` | assets, theme, localization helpers (en, de, es, zh-Hans) |

The optional notification helper (`notify/`, `vaultsync-notify`) watches Syncthing on the homeserver and asks the relay to send APNs wake-ups; see [relay-spec.md](relay-spec.md) for the protocol and [troubleshooting.md](troubleshooting.md) for end-user issues.

## 🏠 VaultSync Hub (`hub/`)

The Hub is an optional self-hosted stack (Docker Compose) that turns "install
Syncthing, exchange device IDs, accept folders" into "run one link, type one
code". It does not change the sync model: the Hub is a normal Syncthing peer
with a coordinator next to it.

```
 server / NAS  (/srv/vaultsync, bind mounts only)
 ┌──────────────────────────────────────────────────────────────┐
 │ syncthing (official image)   ./syncthing  ./vaults/<dir>     │
 │ hub  (vaultsync-hub serve)   host network: udp/tcp 8390      │
 │       ├─ discovery   answers "VSHUB1?" broadcasts on the LAN │
 │       ├─ pairing     SPAKE2 (RFC 9382) with the short code   │
 │       └─ provision   create/share vaults via REST, guarded   │
 │ notify (wake-up helper)      reads config.xml read-only      │
 └──────────────────────────────────────────────────────────────┘
        ▲ 22000 sync (Syncthing TLS, device IDs)     ▲ 8390 pairing (private addresses only)
        │                                            │
   iPhone (VaultSync app)                    computer (`vaultsync` agent)
```

- **Coordinator, not a proxy.** After pairing, devices talk to the Hub's
  Syncthing directly; the coordinator only exchanged the two device IDs and
  configured the folder. Nothing routes through it.
- **Guards mirror the app** (`hub/provision.go`): vaults only under one root,
  each in a directory named in ASCII (the name's slug; beside a vault that
  has it, the slug and six characters of the folder ID; without a slug, the
  folder ID — decision 099), overlap check against every folder, no vault
  over existing content without `vault adopt`, never repoint, never PATCH a
  folder, and never delete a folder or a file — except the empty directory a
  failed vault creation made itself, once Syncthing's folder list, read again,
  holds no such folder (decisions 037, 099). A device goes only by its
  operator's `vaultsync-hub device remove`, which names it by ID, takes it out
  of the Hub's Syncthing and the Hub's state file, and touches no file in a
  vault (`hub/devices.go`, decision 094).
- **Pairing** (`hub/pairing.go`, `hub/pake`): discovery → SPAKE2 → mutual
  confirmation → AES-GCM boxes; codes expire after 24 h and lock after five
  failures (decision 036).
- **Device side**: the pairing client is the package `hub/pairing`, shared by
  the desktop agent `vaultsync` (`desktop/`, decision 046 — the setup link's
  device path installs it), by `vaultsync-hub pair` for a Syncthing you run
  yourself, and through gomobile by the iOS app (decision 045).
