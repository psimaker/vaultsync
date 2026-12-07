# Changelog: VaultSync Hub

This file covers the Hub's program `vaultsync-hub` and its image, released as `hub-vX.Y.Z`; [Update the Hub](../docs/hub.md#update-the-hub) explains how to move to a release. Changes to the setup link's **2) Hub** path and the compose stack are in the [main changelog](../CHANGELOG.md), and VaultSync for Mac and Linux in [desktop/CHANGELOG.md](../desktop/CHANGELOG.md).

## [Unreleased]

### Added

- `vaultsync-hub device remove` removes a device the Hub no longer needs from its Syncthing and every vault, after you type its short ID (#224).
- It refuses the Hub itself and connected devices, and touches no file on the Hub or the device (#224).

### Changed

- `vaultsync-hub status` starts each device's row with its short ID and shows when the device was last seen (#224).

### Fixed

- A pairing or a new code is no longer lost when the server and `vaultsync-hub code` write the pairing state at the same moment (#490).
- Running `vaultsync-hub code` as root no longer locks the server out of the pairing state with "hub state unavailable" (#490).
- A pairing that meets the start of a Syncthing database migration no longer registers a device or creates a vault that Syncthing never got (#448).
- The Hub waits while Syncthing migrates its database after an update, instead of restarting over and over (#448).
- `status`, `vault`, and `vaultsync-hub pair` say that Syncthing is migrating its database and to try again once it answers (#448).
- A vault name in any script, such as 笔记 or Заметки, is accepted, and two names that map to one directory no longer collide (#438).
- No existing vault's directory changes (#438).
- `vaultsync-hub pair` prints a reply that is not proper HTTP as one short line, and nothing sent outside a reply (#323).

## [0.3.1] — 2026-11-16

### Fixed

- Device names drop line separators, direction marks, and control characters, so a name can no longer break a line or move the address beside it (#292).
- `vaultsync-hub pair` shows each Hub's address before its name (#292).
- `vaultsync-hub pair` prints a Hub's error message as one line of at most 300 bytes (#319).

### Security

- The Hub is built with Go 1.26.11, which includes the standard-library security fixes listed under 3.0.0 in the [main changelog](../CHANGELOG.md).

## [0.3.0] — 2026-10-07

### Fixed

- The Hub reports a vault as empty only when it can confirm it; otherwise devices refuse to merge a folder with files into it (#214).
- `vaultsync-hub status` and `vault list` show "unknown" for such a vault, and "1 file" instead of "1 files" (#223).
- `vaultsync-hub pair` asks which Hub printed the code when several answer, instead of spending it on each (#204).

## [0.2.0] — 2026-10-06

### Added

- `vaultsync-hub code` prints a QR code and a pairing link beside each pairing code, for Add Hub in VaultSync (#174, #205).
- `--address` sets the address in the QR code, and `--no-qr` leaves the QR code out (#174, #205).

## [0.1.0] — 2026-09-14

### Added

- `vaultsync-hub` runs beside the Hub's own Syncthing and pairs your devices with a short pairing code such as `TULIP-ANCHOR-42`.
- The Hub sets its Syncthing to keep unlimited conflict copies and 30 days of versions, and turns off usage reporting.
- Vaults never overlap and are never created over existing files without `vault adopt`, and the Hub never changes a folder's path or deletes anything.
- Pairing codes expire after 24 hours and lock after five wrong attempts, and the pairing port answers only private, loopback, and link-local addresses.
- `vaultsync-hub pair` pairs a computer that runs its own Syncthing, and `status`, `vault list`, `vault create`, and `vault adopt` manage the Hub.
