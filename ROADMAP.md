# Roadmap

VaultSync is self-hosted sync for Obsidian: an app for iPhone and iPad, a Hub that runs on your own server, and apps for Mac and Linux. This page shows what is being worked on and what is planned. It gives directions, not dates. Shipped changes are in the [changelog](CHANGELOG.md).

## Now

**A new design for iPhone and iPad.** The next version of the app brings a new look to the app and its widget. Fixes that follow version 3.1 are in the [3.2 milestone](https://github.com/psimaker/vaultsync/milestone/9).

VaultSync 3.1 for iPhone and iPad, a reliability release, has shipped, and so have VaultSync Hub 0.4.0 and VaultSync for Mac and Linux 0.4.0. Their changes are in the [changelog](CHANGELOG.md), the [Hub changelog](hub/CHANGELOG.md), and the [VaultSync for Mac and Linux changelog](desktop/CHANGELOG.md).

## Next

**Version history on iPhone.** On the same network as your Hub, browse the versions it keeps for up to 30 days. Restore a deleted note or save an earlier version alongside the current note ([#272](https://github.com/psimaker/vaultsync/issues/272)).

**A clearer first sync.** Choose a setup guide for your Hub or an existing Syncthing device, including a Windows PC. Check that a note reaches your iPhone and that an edit makes it back. For background sync, see when a wake-up arrived and whether your notes changed.

**Direct pairing on Mac.** Explore connecting an iPhone to a Mac by code without a separate server. Show which changes are still pending while the Mac is offline ([#325](https://github.com/psimaker/vaultsync/issues/325)).

- **VaultSync for Mac and Linux out of preview.** Update notices, a setting for opening at login, and installation through Homebrew ([#303](https://github.com/psimaker/vaultsync/issues/303), [#265](https://github.com/psimaker/vaultsync/issues/265), [#176](https://github.com/psimaker/vaultsync/issues/176)).
- **The Hub in app catalogs.** Start with TrueNAS, with instructions for installing, updating, and restoring a Hub ([#177](https://github.com/psimaker/vaultsync/issues/177)).

## Later

- **Sync without a separate server.** Bring direct pairing to the desktop apps, starting with Mac ([#325](https://github.com/psimaker/vaultsync/issues/325)).
- **A notes window on the computer.** Start with a read-only preview of Markdown notes, then add editing ([#347](https://github.com/psimaker/vaultsync/issues/347)).
- **VaultSync for Windows** ([#217](https://github.com/psimaker/vaultsync/issues/217)).
- **VaultSync for Android** ([#326](https://github.com/psimaker/vaultsync/issues/326)).
- **New vaults from the iPhone.** Create a vault on the Hub without a terminal ([#206](https://github.com/psimaker/vaultsync/issues/206)).
- **Folders of several vaults on the iPhone.** Sync a shared folder that holds several vaults so that Obsidian lists each vault ([#314](https://github.com/psimaker/vaultsync/issues/314)).

## Not planned

- A hosted service that stores your notes. VaultSync syncs between devices you own.

## Feedback

To ask for a feature, open an issue. To support an existing request, add a thumbs-up to it. Bug reports are welcome in the [issue tracker](https://github.com/psimaker/vaultsync/issues).
