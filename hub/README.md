# vaultsync-hub — the VaultSync Hub coordinator

A **Hub** is a self-hosted Syncthing instance that keeps every vault and pairs
Obsidian devices with a short code instead of device IDs, folder dialogs and
Web UIs. This module is the coordinator that runs next to that Syncthing.

```
curl -fsSL https://vaultsync.eu/setup.sh | sh      # → 2) Hub
```

User documentation: [`docs/hub.md`](../docs/hub.md). Design records:
[036 pairing](../docs/decisions/036-hub-pairing-lan-code-pake.md),
[037 storage & configuration rules](../docs/decisions/037-hub-storage-layout-and-config-rules.md).

## What is in here

| Path | Purpose |
|---|---|
| `main.go` | CLI: `init`, `serve`, `code`, `status`, `vault …`, `device remove` (Hub) and `pair` (device) |
| `pake/` | SPAKE2 over edwards25519 (RFC 9382) — the pairing code becomes a session key |
| `pairing/` | device side of pairing protocol v1 and the shared wire types, boxes, code words, discovery, QR link (decision 045) — also linked by the iOS bridge |
| `pairing.go` | the Hub's server side of the protocol: sessions, rate limits, failure counting |
| `discovery.go` | LAN discovery responder (`VSHUB1?` → `VSHUB1 <port> <name>`) |
| `provision.go` | guarded Syncthing changes: vault directories under one root named in ASCII only (the slug, the slug with six characters of the folder ID beside a vault that has it, or the folder ID — decision 099), overlap check, pairing refuses non-empty directories (only the operator's `vault adopt` may take one over), never PATCH a folder |
| `syncthing/` | minimal Syncthing REST client, shared with the device side (`pair`, the desktop agent); tells Syncthing's database migration apart and counts no write done whose answer is not a write's (decision 100) |
| `join/` | device side after pairing: one Hub per code (#204), the Hub as a device, the merge guard that accepts a share (`AcceptShare`) — used by `pair` and the desktop agent |
| `syncthing.go` | how the Hub finds its own Syncthing (`config.xml` API-key discovery) and waits for it, `serve` and `init` also through a database migration (decision 100) |
| `state.go` | Hub state file (pairing scalar, paired devices), atomic 0600 |
| `devices.go` | `device remove`: takes a device the operator names by ID off the Hub's Syncthing and its state file, after a typed confirmation or `--confirm`; touches no file in a vault (decision 094) |
| `docker-compose.yml` | the stack `setup.sh` installs (Syncthing + hub + notify), bind mounts only |
| `scripts/setup.sh` | the one link: menu `1) Obsidian device / 2) Hub` |

## Run the tests

```sh
cd hub
go test ./... -count=1 -race
go vet ./...

# End-to-end with two real Syncthing instances (loopback only; ~15 s):
(cd ../go && make patch && cd _syncthing_patched && go build -tags noassets -o /tmp/st ./cmd/syncthing)
VAULTSYNC_HUB_SYNCTHING_BIN=/tmp/st go test . -run '^TestE2E' -count=1 -v

# Installer
shellcheck -s sh scripts/setup.sh scripts/tests/setup-dry-run-test.sh
scripts/tests/setup-dry-run-test.sh
```

## Environment

| Variable | Default | Meaning |
|---|---|---|
| `SYNCTHING_CONFIG` | probed | path to Syncthing's `config.xml` (API key is read from it) |
| `SYNCTHING_API_URL` | from `config.xml` | override the API address (the container uses the published port) |
| `VAULTSYNC_HUB_STATE` | `/var/lib/vaultsync-hub/state.json` | Hub state file |
| `VAULTSYNC_HUB_VAULTS` | `/var/syncthing/vaults` | vaults root as Syncthing sees it |
| `VAULTSYNC_HUB_VAULTS_LOCAL` | same | vaults root as the hub process sees it |
| `VAULTSYNC_HUB_PORT` | `8390` | pairing (TCP) and discovery (UDP) port; bound on all interfaces, non-private source addresses are refused — never forward it |
| `VAULTSYNC_HUB_NAME` | `VaultSync Hub` | how the Hub introduces itself |

## Release

What a person meets of the image and of `vaultsync-hub` goes into
[CHANGELOG.md](CHANGELOG.md), one `## [X.Y.Z] — date` section per release:
before the tag, its `[Unreleased]` becomes that section. What `setup.sh`'s
**2) Hub** and `docker-compose.yml` change goes into the
[root changelog](../CHANGELOG.md), because the setup link serves `main` from
the moment of a merge; what its **1) Obsidian device** changes goes into
[desktop/CHANGELOG.md](../desktop/CHANGELOG.md).

Tag `hub-vX.Y.Z` on `main`. `hub-docker.yml` publishes
`ghcr.io/psimaker/vaultsync-hub:X.Y.Z` (+ `latest`) and a GitHub release with
`vaultsync-hub_<os>_<arch>` binaries and `SHA256SUMS` — the asset names
`setup.sh` expects. Bump the image tag in `docker-compose.yml` and re-embed it
into `setup.sh` (the dry-run test enforces that both are identical).
