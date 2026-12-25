# Privacy Policy

**Effective date:** December 23, 2026

VaultSync is designed to keep your data on your devices. This policy explains what information is — and isn't — collected.

## Data Collection

VaultSync does not collect note content, usage analytics, advertising identifiers, or tracking data. Your files are synchronized between your own devices using Syncthing's peer-to-peer protocol, over connections that are encrypted end to end between those devices. To find each other, and to connect when no direct connection is possible, your devices use public servers that VaultSync does not operate; [Sync Engine Connections](#sync-engine-connections) describes what they receive. The relay behind the optional VaultSync Plus processes only the limited routing and subscription data described below.

## Sync Engine Connections

VaultSync on iPhone, VaultSync for Mac and Linux, and the VaultSync Hub run Syncthing as their sync engine, with Syncthing's default servers. None of these servers receives note content, file names, or folder or vault names.

- **Global discovery** — the engine announces its Device ID and the addresses at which it can be reached, including its addresses on your local network, to Syncthing's public discovery servers (`discovery-announce-v4.syncthing.net` and `discovery-announce-v6.syncthing.net`), and asks `discovery-lookup.syncthing.net` for the addresses of the devices it syncs with, by their Device IDs. These servers see your public IP address.
- **Local discovery** — every 30 seconds the engine announces its Device ID and addresses on your local network, so that your devices on the same network find each other without a server. Every device on that network can receive these announcements.
- **Relays** — when two of your devices cannot connect directly, their connection passes through a relay from Syncthing's public relay pool, whose list the engine fetches from `relays.syncthing.net`. A relay sees the Device IDs and IP addresses of both devices and how much data passes, but not the data itself: the connection stays encrypted end to end between your devices. While relays are enabled, the engine also keeps a connection to one relay so that your other devices can reach it.
- **NAT traversal** — the engine may ask your router, on your local network, to forward its sync port (UPnP or NAT-PMP). To learn its public address, it sends requests to public STUN servers: Syncthing's own, found through `syncthing.net`, and a built-in list of public STUN servers run by other providers. A STUN server sees your public IP address and port.

Discovery, relays, and NAT traversal let your devices find each other when they are not on the same network. They are on in the iPhone app and on the Hub, which turn them on again each time they start, and in VaultSync for Mac and Linux, which leaves them as Syncthing ships them.

Syncthing's anonymous usage reporting, its crash reporting, and its automatic upgrades are switched off:

- **VaultSync on iPhone and VaultSync for Mac and Linux** switch all three off before the engine first runs.
- **The VaultSync Hub** switches crash reporting off each time it starts, and declines usage reporting unless the Hub's operator has already accepted or declined it in Syncthing's web interface. The Hub's engine never upgrades itself; it changes only with the Hub's container images.

The engine in the iPhone app writes no log (see [Local Synchronization Diagnostics](#local-synchronization-diagnostics)). VaultSync for Mac and Linux keeps the engine's log, which can name vaults and file paths, in the engine's private folder on the computer and sends it nowhere.

## Setup, Downloads, and Pairing

- **Install links** — `https://vaultsync.eu/setup.sh`, `https://vaultsync.eu/notify.sh`, and `https://vaultsync.eu/notify.ps1` forward to the scripts on GitHub; the [website privacy notice](https://vaultsync.eu/privacy.html) covers that request to vaultsync.eu. On a computer, the setup script asks GitHub for the newest release of VaultSync for Mac and Linux and downloads it and its checksums from GitHub. On a Hub, Docker downloads the Hub's container images from GitHub Container Registry (the Hub and the wake-up helper) and Docker Hub (Syncthing). The wake-up helper's own install script downloads the helper from GitHub or GitHub Container Registry. GitHub and Docker Hub see your IP address and what is downloaded.
- **VaultSync for Mac and Linux** downloads the Syncthing release it was built for from GitHub (`github.com/syncthing/syncthing/releases`) during setup, and again when its background service starts and finds that the engine is missing, has changed, or is not the version this release of VaultSync uses, as after an update. GitHub sees the computer's IP address and which archive (operating system and processor type) is downloaded. VaultSync checks the archive against a checksum built into VaultSync before installing it. Apart from this download and the sync engine described above, VaultSync for Mac and Linux connects to nothing on the internet.
- **Pairing with a Hub** happens only on your local network. VaultSync on iPhone or on a computer finds the Hub with a broadcast on that network and sends it the device's Device ID, its name (the computer's name, or the name iOS reports for the iPhone), and the vault you chose, encrypted with a key derived from the pairing code. The Hub is your own server; none of this reaches a server run by VaultSync.

## The Relay

If you subscribe to the optional VaultSync Plus, which wakes VaultSync through the relay, the following data is stored on the relay server (`relay.vaultsync.eu`):

- **Syncthing Device ID** — used to route push notifications to your device
- **APNs device token and a one-way token hash** — the token is used to deliver silent push notifications through Apple Push Notification service; the hash prevents duplicate registrations
- **StoreKit verification record** — original and latest transaction identifiers, product, App Store environment, subscription expiry, transaction signing time, verification time, and whether the registration has completed verified migration
- **Operational timestamps** — when the subscription or push registration was created or updated, when a push was last sent, and when the relay last accepted a wake-up signal for the homeserver Device ID

Like any server, the relay sees the IP address a request comes from; it keeps the address in memory for a few minutes to enforce rate limits, and never writes it to its database or to a log.

VaultSync sends the StoreKit signed transaction when it registers with the relay. The relay verifies it locally against Apple's certificate chain and retains only the verification fields listed above, not the complete signed transaction.

Apple notifies the relay when a VaultSync Plus subscription renews, is refunded, or is revoked (App Store Server Notifications), so that wake-ups continue after a renewal without the app having to be opened. The relay verifies Apple's signature on each notification and uses it only to keep the subscription expiry and the verification time in the verification record current. A notification also carries details of the purchase such as its price and storefront country; the relay neither stores nor logs them.

That's it. **No file content, file names, folder names, or any other metadata about your vaults ever leaves your homeserver for the relay.** The relay receives only a wake-up signal containing the Device ID.

The last-signal timestamp helps the app distinguish a server that has not yet
reached the relay from an iPhone that is still waiting for a wake-up. Because
the current signal is not cryptographically authenticated, this timestamp does
not prove who sent it. It also does not confirm Apple push delivery or successful
file synchronization; only the iPhone can record local wake-up receipt, and sync
progress is evaluated separately. No file or vault metadata is added to this flow.

Every VaultSync Hub includes the wake-up helper. It sends the Hub's Device ID to the relay when it starts and after changes in its vaults, and repeats it at intervals while one of your devices still waits for changes — also when no subscription is linked to that Device ID. Without an active subscription the relay declines the signal and does not store or log it; after a change in a vault, the helper then repeats the signal about once a minute until the relay accepts it.

When the iPhone app shows its VaultSync Plus tab, it checks whether the relay is reachable; that request carries no Device ID or other identifier. With an active subscription, and while the iPhone has received no wake-up in the last 48 hours, the Plus tab and Relay Diagnostics also ask the relay when it last accepted a signal from each server you registered; Relay Diagnostics asks as well when you run its check. That request carries the server's Device ID and the StoreKit signed transaction. The app repeats it a few times at growing intervals while the screen stays open, then stops. The relay verifies the transaction and neither stores nor logs anything from the request.

## Local Synchronization Diagnostics

Relay Diagnostics includes an optional synchronization-path check that begins
only after you tap its button. It takes a fresh local sync-engine baseline and
keeps the current result in memory, separately for each eligible server/folder
pair. Folder and device names are used only to label that local Diagnostics
screen. The random check identifier and per-folder results are not written to
storage, sent to the relay, or included in logs. Leaving the screen,
cancelling, locking protected data, or an app-lifecycle interruption stops the
finite check.

The check is passive. It creates no marker or probe file, performs no rescan,
and does not rename, overwrite, move, or delete vault data. It only observes
whether the sync engine applies a fresh incoming file change after the local
baseline. Such an observation proves local data progress during the check
window; it does not prove network transfer, upload, controlled download, or a
complete roundtrip. A successful check also cannot guarantee that iOS will
grant future background execution.

VaultSync stores two local timestamps in app preferences: the last silent-push
background-sync start and the last fresh incoming file application observed
during such a run. A timestamp written by older versions from a generic “sync
finished” result is intentionally ignored because it is weaker evidence; that
old timestamp is left untouched only so a rollback can still read the older
app's state. The new timestamps contain no device, folder, vault, path, file,
account, transaction, or check identifier and are removed when the app's local
data is deleted.

Relay diagnostic failures are stored locally as a fixed context, error category,
optional HTTP status, and time. Response bodies are never persisted. Older
free-form Relay diagnostics are deleted when read. Older background outcomes
retain only their time, fixed trigger category, and result during migration;
their free-form detail is discarded and the legacy record is removed. This
migration does not touch subscription state, provisioning, APNs registration,
folder mappings, sync identities, or wake-up history.

In plain text, the iPhone app's operational logs contain only generic states,
bounded counts, durations, status codes, and fixed error categories, and may
contain folder IDs. Values that come from you or your devices, such as a Hub's
name and address during pairing, a vault's label, or an error message, are
logged only as private values, which the system log redacts unless private
logging is enabled on the device. `vaultsync-notify` operational logs contain
only generic states, bounded counts, durations, status codes, and fixed error
categories. The helper does not log Device IDs, folder IDs, event markers,
endpoint URLs, configuration paths, Syncthing API keys, or raw request/response
bodies. Unfiltered embedded Syncthing logging is disabled because its upstream
attributes can include file paths, folder IDs, or peer IDs. None of the local
diagnostic values above is sent to the relay. The relay never receives a file
name, folder or vault name, file or vault path, file content, or diagnostic
check identifier.

### Optional Helper Diagnostics Runtime

The published helper contains an optional local runtime for the
authenticated diagnostics protocol. Publication or installation alone does not
activate it. VaultSync 2.0.0 and later include the separately user-initiated
Controlled Diagnostics flow described below; the app still cannot activate an
unconfigured helper. The runtime starts only when an operator separately
supplies both a read-only diagnostics configuration and a writable private state
directory; otherwise it creates no listener, credential, mapping, namespace, or
artifact.
The supported runtime accepts only a private owner-only, single-link config file
and rejects activation on non-Linux binaries.

When explicitly configured, the runtime listens only on the exact
operator-selected local/LAN/VPN address, requires TLS 1.3 with an out-of-band
SPKI pin, and requires exact application signatures. Pairing uses a one-time QR
secret shown only to the local operator. The read-only operator configuration
contains the selected local folder ID and a fixed mount alias. The helper stores
its signing and TLS private keys, a digest of that folder ID, opaque
homeserver/folder bindings, authorized app public keys, epochs, revocations, and
the alias mapping in the separate non-synchronized state directory. It stores no
raw host folder path, app private key, note content, folder/vault name, user
filename, operation payload, or operation-proof history there.

The runtime's fixed endpoints can process upload-attestation and
response/cleanup messages only after explicit pairing and namespace
authorization. Request and response payloads are each exactly 256 random bytes.
Operation IDs, nonces, digests, signatures, bindings, epochs, and message bytes
remain in memory and the authenticated namespace artifacts; there is no
operation database. Authenticated cleanup targets only exact message digests
and cannot erase backups, versions, remote history, conflict copies, or
tombstones. A synchronized helper attestation is control data and cannot become
upload evidence without the exact pinned local-channel response for the active
query.

The supported host installer reads the canonical folder path only for its
explicit one-shot mutation and runtime bind. It verifies the pre-bind source
device/inode inside the one-shot container, then derives an ephemeral SHA-256
binding over folder ID, canonical path, fixed alias, and namespace device/inode.
Only that digest enters the long-running container environment; neither it nor
the raw path enters protocol messages or logs. The runtime also pins the local
Syncthing Device ID across each preflight. The supported package accepts only an
exact loopback HTTP Syncthing API endpoint and rejects HTTP redirects from
Syncthing, Relay, and the local operator channel.
The folder and expanded-ignore responses used for that preflight are bounded by
fixed byte, entry-count, and pattern-length limits.

All remote and local diagnostics mutations are serialized by one protected
cross-process lock. Crash completion is forward-only and stores no pending
signed enablement body: an explicit rerun may resume only a root already bound
by the protected root record, current helper key/epoch, exact digest/signature,
fixed layout, source identity, and fresh local Syncthing checks. It creates
nothing in recovery mode and cannot adopt an unregistered or conflicting root.

The helper logs no pairing QR, secret, key or pin bytes, Device/folder ID or
digest, opaque binding, nonce, transcript fingerprint, signed body, namespace
path, mount alias, operation value, or artifact name. It creates no diagnostics
telemetry, crash annotation, support-bundle export, relay/APNs/StoreKit
call, discovery request, trust adoption, share, rescan, or Syncthing
configuration/ignore change. VaultSync 2.0.0 and later can set upload evidence
after an exact pinned helper attestation and, only after an accepted upload,
download evidence from a fresh local apply of the exact authorized helper
response in the same active operation; the app derives the causal roundtrip
only from that one upload-then-download chain. A complete download acceptance has
run only against injected test event streams plus byte-exact artifacts from
isolated local Syncthing instances; no download or roundtrip has been observed
on a physical device.

Before the supported installer creates the namespace, the app must send a valid
signed enablement and the local operator must choose an exact existing Syncthing
folder and give explicit consent. The visible root name is always
**VaultSync Diagnostics**. Before mutation, the installer displays the exact
resulting path and requires a separate acknowledgement that the operator accepts
possible copies in peers, backups, versions, conflicts, and tombstones.
The folder and its protocol files would be visible like other synchronized
files in Obsidian, Apple Files or another file browser, on every configured
Syncthing peer, and in filesystem backups. They could also appear in Syncthing
versioning (including `.stversions`), remote file history, conflict copies,
deletion records, or tombstones.

The namespace is limited to fixed protocol filenames containing random
installation and operation identifiers, public-key identifiers, signatures,
hashes, counters, expiry times, and fixed status values. It must never contain
note content, user-derived filenames, vault or folder names, local display
labels, Syncthing credentials, helper credentials, or relay contract
data. Local display labels remain on the device. Helper credentials and local
authorization state remain in a separate, non-synchronized helper state store.
Nothing in this namespace is sent to the relay.

Every app installation has an independently paired stable identifier and its
own immutable authorization chain. A separately paired installation can join an
already authenticated namespace only after its own signed authorization; no
trust or identity is inherited. Revoking an app leaves its immutable signed
history in the synchronized namespace. Later helper-key manifests can advance
the namespace for another active installation without rewriting those historical
records, and the active installation must still add a fresh signed authorization
epoch before operations resume. Before a namespace-wide helper manifest is
written, the helper repeats the pinned Device ID, folder/ignore, root, and exact
mount-binding preflight for every affected namespace.

Expiry and bounded cleanup apply only to the exact authenticated live operation
artifacts owned by the helper. Cleanup does not erase the namespace root,
README, manifests, authorization records, credentials, backup copies, versioned
copies, conflict copies, remote history, or tombstones. Backups, `.stversions`,
remote history, and tombstones can retain diagnostics artifacts beyond their
live expiry or cleanup time according to the operator's Syncthing and backup
policies. Disabling or rolling back diagnostics stops future activity but does
not promise deletion from the live folder, peers, backups, versions, history,
or tombstones. Those copies require deliberate operator removal under the
policies of each system that retains them.

Only rootful Docker Engine on an explicitly confirmed standard Linux host, with
an exact host bind of the existing namespace subdirectory, is supported for this
diagnostics runtime. Its container root is read-only; all capabilities are
dropped; it runs as the exact non-root config owner; config is read-only; state
is separate; and the parent vault is absent at runtime. Docker named volumes,
rootless Docker, remote Docker daemons/contexts, non-Unix Docker endpoints, NAS
packages, Docker Desktop, WSL, remote/NAS/FUSE filesystems, Linux binary/systemd
installs, macOS packaging, and Windows packaging remain unsupported unless their
isolation and rollback are separately proven.

### Optional App Pairing and Namespace Control

VaultSync 2.0.0 and later include a separate Controlled Diagnostics Settings
surface for the authenticated helper control plane. Opening the surface performs
only a read-only inspection. An app upgrade, launch, settings visit, Relay
wake-up, or ordinary sync creates no diagnostics key, marker, pairing, network
request, namespace, artifact, share, peer, or trust decision.

The first mutation requires the user to select one already configured
homeserver and shared folder, accept localized consent, and scan or paste a
five-minute invitation generated by the local helper operator. VaultSync then
stores an installation signing seed and scoped pairing records only in the
dedicated non-synchronizable, device-only diagnostics Keychain service, bound
to a complete-protection app-container marker. The records contain opaque
bindings, public keys and identifiers, epochs, the TLS pin, fixed endpoint, and
exact latest control messages needed for idempotent retry. They contain no QR
secret, note content, user filename, folder path/name, operation payload, or
upload/download history, and they are not sent to the relay.

Pairing uses TLS 1.3, an exact QR-pinned leaf SPKI, mutually signed canonical
messages, and an app/operator comparison of a 12-hex transcript fingerprint.
There is no automatic discovery, trust transfer, public default port, Relay
tunnel, redirect, or weaker fallback. Capability negotiation is authenticated
but creates no synchronized artifact and provides no upload, download, or
roundtrip evidence.

Namespace enablement is a later, separate user action and remains only a signed
request until the helper operator separately confirms the exact folder/path and
retention warning. The app never creates or adopts the visible `VaultSync
Diagnostics` folder. It accepts ownership only after fixed, symlink-resistant
local reads validate the helper-signed root and the exact helper-countersigned
app authorization received through Syncthing. Credential rotation requires a
fresh immutable authorization epoch before operations can resume.

Revocation, app downgrade, or lost-key recovery stops new app activity but does
not delete the helper authorization, namespace, peer copies, backups, versions,
conflicts, history, or tombstones. Lost-key recovery deliberately requires new
pairing and a separate operator revocation of the surviving old authorization.
See the [current architecture](docs/architecture.md).

### Explicit Foreground Upload and Download Check

After separate pairing, capability negotiation, app consent, operator namespace
creation, and helper-countersigned authorization, VaultSync 2.0.0 and later offer
a distinct foreground upload and download check. It starts only after a new user
tap and confirmation. Opening Settings, upgrading or launching the app, checking
capability, ordinary synchronization, Relay/APNs activity, or background execution
never starts it.

The app revalidates the exact existing settled `sendreceive` folder, one
designated connected and unpaused peer, current engine generation, authenticated
namespace, expanded Syncthing ignore behavior, and an empty operation slot. It
does not discover, add, share, pause, reconfigure, trust, or create any
Syncthing folder, peer, namespace, or ignore rule. If any precondition fails,
no operation artifact is created.

For one accepted start, the app generates a random operation identifier, two
random nonces, and exactly 256 random request bytes in memory. It exclusively
creates one app-signed request in the already authorized visible namespace,
rescans only the selected folder, and sends one app-signed query byte-for-byte
on at most eight bounded polls to the fixed TLS-1.3/SPKI-pinned helper endpoint.
Only the exact paired-helper signature and complete Decision 024 binding for
that active request/query can set the separate in-memory `upload observed`
field. HTTP status, reachability, request creation, rescan, timestamps, index or
idle state, and a synchronized attestation copy cannot set it. After an accepted
upload the same operation captures a fresh event-cursor, wall-clock, and
engine-generation baseline, sends one signed response authorization over the
pinned endpoint, and sets the separate `download observed` field only after a
fresh successful local apply of the exact expected response path plus complete
signature, binding, digest, nonce, payload, and TTL validation of that file. A
response existing before the baseline, arriving after an engine restart, or
failing any validation can never set it; an invalid file at the exact path ends
the operation as a conflict, and every terminal outcome after upload keeps the
upload field visible as a partial result. The separate roundtrip field derives
only when this same operation's upload and download acceptances complete for
the exact validated chain; it is a scoped causal propagation claim, never
global sync health, future delivery, byte accounting, or a direct-peer claim.

The active operation, request/query bytes, random values, digests, poll state,
and evidence are not persisted in preferences, Keychain, logs, telemetry,
crash reports, support bundles, Relay, APNs, StoreKit, or pairing records.
Leaving the view, cancellation, refresh, app/engine restart, target or
credential change, timeout, or conflict ends the operation, and a late response
cannot upgrade it. The request, helper attestation, and helper response are
synchronized opaque files and may remain in live folders, peers, backups,
versions, conflict copies, remote history, deletion records, or tombstones. Expiry, app rollback, or live
cleanup does not promise removal of those retained copies; they never regain
validity or become evidence.

The [current architecture](docs/architecture.md) describes this check.

### Data Security

- APNs device tokens are encrypted at rest (AES-256-GCM)
- Tokens that Apple reports as invalid are deleted automatically
- StoreKit signed transactions and transaction identifiers are not written to application logs

### Subscriptions

Subscription billing is handled entirely by Apple through StoreKit. VaultSync does not process or store payment-card or billing information.

## Third-Party Services

VaultSync uses **no tracking SDKs, no analytics, and no advertising**. VaultSync Plus subscriptions use Apple's App Store/StoreKit for purchase confirmation, Apple's App Store Server Notifications for renewals, refunds, and revocations, and Apple Push Notification service (APNs) for silent wake-ups. Each time it starts, the iPhone app registers with APNs, and Apple issues it a device token, which the app keeps in the iPhone's Keychain and sends only to the relay: to register for wake-ups while a VaultSync Plus subscription is active, and to remove that registration when the subscription ends.

Under "Support VaultSync" in Settings, the app also offers one-time contributions through the App Store, "Small Contribution" and "Big Contribution", which unlock nothing; Apple handles their billing. If Apple reports a contribution to the relay, the relay ignores the notification and neither stores nor logs its details.

The sync engine uses Syncthing's public discovery servers, relays, and STUN servers, described under [Sync Engine Connections](#sync-engine-connections). Setup and VaultSync for Mac and Linux download from GitHub, and a Hub's container images come from GitHub Container Registry and Docker Hub. VaultSync does not operate any of these servers; their operators' privacy policies apply.

## Your Rights (GDPR)

You can request deletion of all data associated with your device at any time by contacting us. Upon request, we will remove your Device ID, APNs registration, StoreKit verification record, last-signal time, and associated operational timestamps from the relay server. VaultSync does not operate the Syncthing, GitHub, or Docker Hub servers named above and holds nothing of what they receive.

## Contact

For privacy-related questions or data deletion requests:

**Email:** umut.erdem@protonmail.com

## Changes

If this policy changes, the updated version will be published in this repository with a new effective date.
