# Changelog

This file covers VaultSync for iPhone and iPad, the notification helper `vaultsync-notify`, the setup script, and the Hub's compose stack. VaultSync for Mac and Linux has its own changelog in [desktop/CHANGELOG.md](desktop/CHANGELOG.md), and the Hub's program and image in [hub/CHANGELOG.md](hub/CHANGELOG.md). Changes to the setup script and the Hub's compose stack take effect when they are merged, not with a release.

## [Unreleased]

### Changed

- On a Mac, the next release of the notification helper needs macOS 13 or later; version 2.0.3 is the last that runs on macOS 12 ([#648](https://github.com/psimaker/vaultsync/pull/648)).
- VaultSync and the next release of the notification helper are built with Go 1.27.5 ([#648](https://github.com/psimaker/vaultsync/pull/648)).
- On macOS 12 and older, the install script of the notification helper stops with the reason before any download, and a helper already installed keeps running ([#650](https://github.com/psimaker/vaultsync/pull/650)).
- The sheet for adding a device by its ID is titled "New Device" ([#669](https://github.com/psimaker/vaultsync/issues/669)).

### Fixed

- The setup script suggests switching the Hub to Syncthing 2.x only when the Syncthing log reports an unsupported config version ([#500](https://github.com/psimaker/vaultsync/issues/500)).
- A tap on one action in Controlled Diagnostics no longer also runs the other actions of that pairing, such as removing it ([#663](https://github.com/psimaker/vaultsync/issues/663)).
- In Controlled Diagnostics, the button that starts the upload and download check shows its whole title, and at larger text sizes a paired target's names and notes are whole too ([#681](https://github.com/psimaker/vaultsync/issues/681)).
- In German and Spanish, the sheets for adding a device and choosing a vault show their whole title; in German, sync progress no longer breaks before the percent sign ([#669](https://github.com/psimaker/vaultsync/issues/669)).
- The sheet that recommends sync filters is titled "Filters", so its title is no longer cut off in Spanish ([#674](https://github.com/psimaker/vaultsync/issues/674)).
- On iOS 18 and iOS 26, German texts no longer lose their last words to "…", for example in the first setup and in Controlled Diagnostics ([#677](https://github.com/psimaker/vaultsync/issues/677)).

## [3.1.0] — 2026-12-21

### Added

- The [Hub guide](docs/hub.md#move-your-hub-to-syncthing-2x) describes how to move an existing Hub from Syncthing 1.x to 2.x, with a backup first and a way back to 1.x ([#450](https://github.com/psimaker/vaultsync/pull/450)).

### Changed

- The question before syncing into a folder that contains files now says combining can leave a note as two versions, one a conflict copy, and bring back deleted notes ([#331](https://github.com/psimaker/vaultsync/issues/331)).
- A note you delete, rename, or move on this iPhone while another device's newer version waits comes back under its old name with that version, beside any renamed one ([#636](https://github.com/psimaker/vaultsync/issues/636)).
- An edit made on this device while VaultSync stays open, as in Split View on iPad, syncs within about 75 seconds, or at once with pull to refresh ([#635](https://github.com/psimaker/vaultsync/issues/635)).
- The notification helper's installer and `vaultsync-notify --doctor` point to the Plus tab, or to the Relay tab in VaultSync 3.0.0 and earlier ([#405](https://github.com/psimaker/vaultsync/pull/405)).
- New Hubs run VaultSync Hub 0.4.0, which adds `vaultsync-hub device remove` and waits while Syncthing migrates its database; the setup link offers existing Hubs the move ([#224](https://github.com/psimaker/vaultsync/issues/224), [#448](https://github.com/psimaker/vaultsync/issues/448)).

### Fixed

- A note whose update from another device is interrupted, by VaultSync closing or a failed write, now gets the update instead of disappearing on every device ([#636](https://github.com/psimaker/vaultsync/issues/636)).
- A note deleted on another device that cannot be deleted on this iPhone yet is deleted on a later try instead of coming back on every device ([#636](https://github.com/psimaker/vaultsync/issues/636)).
- "Always skip on this iPhone" removes only conflict copies its filters cover, so it no longer deletes copies on your other devices ([#617](https://github.com/psimaker/vaultsync/issues/617)).
- "Always skip on this iPhone" now filters only the note and its conflict copies; filters it wrote in VaultSync 3.0.1 or older [stay unchanged](docs/troubleshooting.md#filters-written-by-vaultsync-301-or-older) ([#617](https://github.com/psimaker/vaultsync/issues/617)).
- A share accepted while Syncthing is busy no longer syncs into a folder that was replaced, or an empty folder that got files, after VaultSync checked it ([#613](https://github.com/psimaker/vaultsync/pull/613)).
- A share accepted while Syncthing is still applying a vault's new location can no longer end up syncing the same folder as that vault ([#612](https://github.com/psimaker/vaultsync/pull/612)).
- Syncing no longer stops for every vault with "Folder Path Missing" or "too many open files" when all vaults together hold more than about 10,000 files and folders ([#635](https://github.com/psimaker/vaultsync/issues/635)).
- A conflict copy whose note was deleted on another device shows its text with "Restore Note" and "Delete Conflict Copy", and VaultSync no longer deletes it without asking ([#604](https://github.com/psimaker/vaultsync/issues/604)).
- "One Vault Is Nested Inside Another" now says to copy every missing or different note from the leftover copy into the inner vault, keeping both versions, before deleting it ([#598](https://github.com/psimaker/vaultsync/issues/598)).
- "Two Vaults Are Sharing One Folder" now says to set aside every note written or changed since the clean copy was made, also on this iPhone, before restoring it ([#598](https://github.com/psimaker/vaultsync/issues/598)).
- A copy put in a vault's place is no longer synced as the vault, which could delete or overwrite newer notes on your other devices ([#329](https://github.com/psimaker/vaultsync/issues/329)).
- A copy already in a vault's place when VaultSync first checks after updating to 3.1.0 is still mistaken for the vault, once ([#329](https://github.com/psimaker/vaultsync/issues/329)).
- A vault whose folder was replaced by another folder stops syncing, shows "A Different Folder Is in the Vault's Place", and resumes once its own folder is back ([#329](https://github.com/psimaker/vaultsync/issues/329)).
- A vault VaultSync cannot check shows "Folder Could Not Be Checked" and does not sync until the check succeeds ([#329](https://github.com/psimaker/vaultsync/issues/329)).
- Removing a vault whose place holds another folder makes its share ask before it syncs into a folder that already holds files ([#329](https://github.com/psimaker/vaultsync/issues/329)).
- A vault moved out of iCloud Drive and back into its place can stop with "A Different Folder Is in the Vault's Place"; remove it and accept it again ([#329](https://github.com/psimaker/vaultsync/issues/329), [#337](https://github.com/psimaker/vaultsync/issues/337)).
- Accepting a vault again into a folder with an earlier copy no longer replaces newer notes, but it can still bring back notes deleted since ([#331](https://github.com/psimaker/vaultsync/issues/331)).
- A yes to the question before combining a share with a folder counts only for the folder it named; if the share would now go elsewhere, nothing is combined ([#552](https://github.com/psimaker/vaultsync/issues/552)).
- The conflict screens label the two versions "Current Note" and "Conflict Copy" and name whose change won, instead of device labels that could be reversed ([#544](https://github.com/psimaker/vaultsync/issues/544)).
- Shares you set aside with "Ignore for Now" stay set aside when VaultSync cannot read the list of shares, so none is accepted by itself once it can ([#464](https://github.com/psimaker/vaultsync/issues/464)).
- A vault you remove stays removed when VaultSync is closed right after, because each settings change is on disk once VaultSync shows it ([#465](https://github.com/psimaker/vaultsync/issues/465)).
- If VaultSync cannot write a settings change to disk, as on a full disk, it does not tell you, and a removed vault can come back ([#465](https://github.com/psimaker/vaultsync/issues/465)).
- A settings change made during a background run is on disk before Syncthing stops, so the next start no longer misses it ([#302](https://github.com/psimaker/vaultsync/issues/302)).
- The share of a vault you removed is never accepted again by itself, also when Syncthing takes more than 30 seconds to remove the vault ([#343](https://github.com/psimaker/vaultsync/issues/343)).
- Removing a vault that Syncthing is slow to remove no longer reports "Network Error"; if Syncthing never confirms it, VaultSync asks you to remove the vault again ([#343](https://github.com/psimaker/vaultsync/issues/343)).
- After iOS moves VaultSync's storage, as after a restore, a vault is never pointed at, inside, or around another vault's folder; its card shows how to go on ([#330](https://github.com/psimaker/vaultsync/issues/330)).
- After iOS moves VaultSync's storage, two vaults that share one folder, or one inside the other, keep their old paths, each with a card, until one is removed ([#330](https://github.com/psimaker/vaultsync/issues/330)).
- A folder reached through a link, or by its name spelled in another Unicode form, counts as the same folder when VaultSync checks vaults for overlap ([#441](https://github.com/psimaker/vaultsync/issues/441)).
- Accepting a share while Syncthing is busy is no longer reported as failed; it waits under "Pending Shares" as "Accept Not Confirmed Yet" ([#341](https://github.com/psimaker/vaultsync/issues/341)).
- A vault you removed is offered again under "Pending Shares" right away, without restarting VaultSync, while the device that shares it is connected ([#341](https://github.com/psimaker/vaultsync/issues/341)).
- "Reconnect to Obsidian" no longer cuts off vaults that still sync; another folder is offered only while no other vault is set up in the current one ([#518](https://github.com/psimaker/vaultsync/pull/518)).
- VaultSync keeps each vault's last sync time, and does not notify you twice of the same conflicts, when Syncthing stops during a read ([#477](https://github.com/psimaker/vaultsync/issues/477)).
- When a Hub never answers outside a database conversion, the setup link shows the Hub's log instead of Syncthing's, which can hold device IDs, vault names, and the server's address ([#364](https://github.com/psimaker/vaultsync/issues/364)).
- The setup link waits while a Hub's Syncthing converts its database to 2.x and shows its progress, instead of giving up after about nine minutes ([#364](https://github.com/psimaker/vaultsync/issues/364)).
- The setup link changes a Hub's `.env` and `docker-compose.yml` only after the images are downloaded, so a failed download no longer leaves the Hub unable to start ([#368](https://github.com/psimaker/vaultsync/issues/368)).
- A shared vault's new folder is named without invisible or direction-changing characters and is at most 143 bytes long, and existing folders keep their names ([#533](https://github.com/psimaker/vaultsync/pull/533)).
- A share whose name is too long for a folder on the iPhone no longer fails with "Configuration Error" ([#533](https://github.com/psimaker/vaultsync/pull/533)).
- A vault whose folder was moved no longer shows a "Configuration Error" after "Reconnect to Obsidian"; it shows only its own card ([#374](https://github.com/psimaker/vaultsync/issues/374)).
- With only paused vaults, returning to the app no longer shows "Could Not Start Sync" ([#511](https://github.com/psimaker/vaultsync/pull/511)).
- Cards for a vault whose folder is gone or unreadable no longer show the app's storage path ([#378](https://github.com/psimaker/vaultsync/issues/378)).
- The widget shows its status in German, Spanish, and Chinese, and its button labels fit without being cut off ([#360](https://github.com/psimaker/vaultsync/issues/360)).
- The buttons in "Add Hub" keep their full color while waiting for your Hub, so the spinner and its text are readable ([#354](https://github.com/psimaker/vaultsync/issues/354)).
- When something at a Hub's address answers "Add Hub" with something other than HTTP, VaultSync logs one line of at most 300 bytes ([#323](https://github.com/psimaker/vaultsync/issues/323)).
- Vaults and devices are listed by name and no longer swap places while you look at them ([#345](https://github.com/psimaker/vaultsync/issues/345)).
- Four buttons with hard-to-read text in dark mode use the app's button colors and meet 4.5:1 contrast ([#353](https://github.com/psimaker/vaultsync/issues/353)).
- "Set Up Your Server" no longer offers a `docker run` command with the `latest` image tag; it shows the installer's `--dry-run` preview and links the setup guide ([#588](https://github.com/psimaker/vaultsync/issues/588)).
- The `docker run` command in the notification helper's guide runs the helper as the owner of `config.xml`, which helper 2.0 and later need ([#588](https://github.com/psimaker/vaultsync/issues/588)).

### Security

- Resolving a conflict can no longer send a note from another vault to a device you share this vault with, if that device prepared the conflict copy ([#151](https://github.com/psimaker/vaultsync/issues/151)).
- A device you share a vault with can no longer request data that VaultSync recently sent from another vault, an issue [Syncthing 2.2.0](https://github.com/syncthing/syncthing/releases/tag/v2.2.0) also fixes ([#600](https://github.com/psimaker/vaultsync/pull/600)).
- VaultSync is built with Go 1.26.12, which fixes vulnerabilities in net/http, mime, and mime/multipart ([#586](https://github.com/psimaker/vaultsync/pull/586)).
- Syncthing in VaultSync uses `golang.org/x/net` 0.64.0, which fixes vulnerabilities in its `http2` and `idna` packages ([#586](https://github.com/psimaker/vaultsync/pull/586)).
- The notification helper 2.0.3 is built with Go 1.26.12, which fixes the 12 high-severity vulnerabilities reported for 2.0.2, and its installer and `notify/docker-compose.yml` use it by default ([#266](https://github.com/psimaker/vaultsync/issues/266)).
- New Hubs run the notification helper 2.0.3, and running the setup link again moves an existing Hub to it ([#266](https://github.com/psimaker/vaultsync/issues/266)).

## [3.0.1] — 2026-11-24

### Changed

- The Cloud Relay subscription is now called VaultSync Plus, what it adds is called Background Sync, and the Relay tab is now the Plus tab.
- In the activity history, a background run is titled "Background Run", whatever started it.

### Fixed

- The yearly plan shows again how much it saves compared with paying monthly for a year ([#352](https://github.com/psimaker/vaultsync/issues/352)).
- Support VaultSync in Settings shows both one-time contributions, not only the smaller one ([#391](https://github.com/psimaker/vaultsync/issues/391)).

## [3.0.0] — 2026-11-18

### Added

- Add Hub pairs VaultSync with your Hub when you type its pairing code or scan its QR code, with no device ID to type ([#174](https://github.com/psimaker/vaultsync/issues/174)).
- Pairing with a Hub uses SPAKE2, so nobody on the network can learn the code or pose as your Hub, and the code goes only to local addresses ([#174](https://github.com/psimaker/vaultsync/issues/174)).
- A vault paired through Add Hub arrives in a folder of its own and never syncs into a folder with files without asking ([#174](https://github.com/psimaker/vaultsync/issues/174)).
- VaultSync finds the Hub on your local network, or uses the address in its QR code, and offers a choice when several Hubs answer ([#174](https://github.com/psimaker/vaultsync/issues/174)).
- When every vault on the Hub is already on this iPhone, Add Hub reconnects this iPhone and the Hub instead ([#174](https://github.com/psimaker/vaultsync/issues/174)).
- Scanning a Hub's QR code in Add Device offers Add Hub instead of an error ([#174](https://github.com/psimaker/vaultsync/issues/174)).
- `vaultsync-hub code` prints a QR code and a pairing link beside the code; `--no-qr` leaves the QR code out and `--address` sets the address ([#174](https://github.com/psimaker/vaultsync/issues/174)).
- New Hubs set up with the setup link run VaultSync Hub 0.3.0, which checks that a vault is empty before a device joins it with files ([#214](https://github.com/psimaker/vaultsync/issues/214)).
- New Hubs run VaultSync Hub 0.3.1, which keeps device names free of line breaks, direction marks, and control characters, and shortens error messages ([#292](https://github.com/psimaker/vaultsync/issues/292), [#319](https://github.com/psimaker/vaultsync/issues/319)).
- VaultSync Hub 0.2.0 shows the QR code for Add Hub; an existing Hub moves by setting `VAULTSYNC_HUB_IMAGE` in `.env` ([#205](https://github.com/psimaker/vaultsync/issues/205)).
- VaultSync may show the system's rating prompt once per version, after sync has completed on three different days and only while nothing needs your attention ([#327](https://github.com/psimaker/vaultsync/issues/327)).

### Changed

- A new Hub starts on Syncthing 2.x; an existing Hub stays on 1.x until its owner moves it, because 1.x cannot start on a converted database ([#301](https://github.com/psimaker/vaultsync/issues/301)).
- Running the setup link again on an existing Hub offers to move it to the newer Hub release, and changes `.env` only after your yes ([#216](https://github.com/psimaker/vaultsync/issues/216)).
- The setup link leaves a custom image alone, edits `.env` only in the plain form it writes itself, and without a terminal says how to change it ([#216](https://github.com/psimaker/vaultsync/issues/216)).
- An exported `VAULTSYNC_HUB_IMAGE` no longer overrides an existing Hub's `.env` when the stack restarts ([#216](https://github.com/psimaker/vaultsync/issues/216)).
- A new design opens the home screen with one status card, followed by sync issues, pending shares, and your vaults in cards ([#187](https://github.com/psimaker/vaultsync/issues/187)).
- Every vault shows its own status, the same on the home screen and on its own screen, with its files, size, and devices ([#187](https://github.com/psimaker/vaultsync/issues/187)).
- Sharing a vault with a device is a labeled switch, and on the conflict screen "Keep Both" comes first ([#187](https://github.com/psimaker/vaultsync/issues/187)).
- Setup is a single screen, and text on the new cards, chips, and buttons meets WCAG AA contrast ([#187](https://github.com/psimaker/vaultsync/issues/187)).
- The widget and the remaining list screens share the new design, and the widget's Sync Now button is easier to read ([#201](https://github.com/psimaker/vaultsync/issues/201)).

### Fixed

- A copy of a vault made on this iPhone is no longer taken for the vault when its folder is gone, which could delete notes on other devices ([#315](https://github.com/psimaker/vaultsync/issues/315)).
- When the folder found in a vault's place is a copy, the vault stays stopped and its card under Sync Issues explains how to go on ([#315](https://github.com/psimaker/vaultsync/issues/315)).
- A vault you moved to another folder under "On My iPhone" continues syncing where it is ([#315](https://github.com/psimaker/vaultsync/issues/315)).
- The question before combining a share with a folder that holds files no longer recommends combining with an earlier copy, which can replace newer notes ([#308](https://github.com/psimaker/vaultsync/issues/308)).
- A folder you chose with "Choose Vault…" is reused only while the same Obsidian folder is selected; elsewhere, syncing into a folder with files asks first ([#270](https://github.com/psimaker/vaultsync/issues/270)).
- A vault whose folder was moved or deleted no longer gets an empty folder of its name at the old place, so it can continue where you moved it ([#371](https://github.com/psimaker/vaultsync/issues/371)).
- A vault always arrives in a folder of its own inside the folder you gave VaultSync access to, where Obsidian lists it ([#270](https://github.com/psimaker/vaultsync/issues/270)).
- On a new install, the first folder you connect must be Obsidian's own folder with a vault in it; other folders are declined with the right steps ([#270](https://github.com/psimaker/vaultsync/issues/270)).
- A vault Obsidian cannot show is pointed out under Sync Issues, with the steps to bring it into Obsidian; nothing is moved ([#270](https://github.com/psimaker/vaultsync/issues/270)).
- While VaultSync uses a folder that is not Obsidian's own, new shares wait under Pending Shares until you choose "Keep It This Way" ([#270](https://github.com/psimaker/vaultsync/issues/270)).
- Every pending share says where it will arrive, whether that folder holds files, and when Obsidian will not list it ([#270](https://github.com/psimaker/vaultsync/issues/270)).
- When VaultSync declines a folder or a share, it shows the reason and the next step instead of "unexpected error" ([#270](https://github.com/psimaker/vaultsync/issues/270)).
- "Folder Path Missing" says to move the folder back, or to remove the vault and accept it again, instead of recreating the folder ([#308](https://github.com/psimaker/vaultsync/issues/308)).
- The help for finding Obsidian's folder explains how to tell it apart from a folder named "Obsidian" that you made yourself ([#317](https://github.com/psimaker/vaultsync/issues/317)).
- The steps to bring a vault back say to reopen VaultSync before you accept it again under Pending Shares ([#316](https://github.com/psimaker/vaultsync/issues/316)).
- Pending shares are listed by name and no longer swap places while you look at them ([#342](https://github.com/psimaker/vaultsync/issues/342)).
- The status card no longer says "All Synced" while a vault is still waiting for its first sync ([#187](https://github.com/psimaker/vaultsync/issues/187)).
- Cloud Relay texts no longer promise that changes arrive the moment they happen; iOS decides when a wake-up arrives ([#200](https://github.com/psimaker/vaultsync/issues/200)).
- The Cloud Relay plan picker's text meets WCAG AA contrast in light mode, dark mode, and with Increase Contrast ([#199](https://github.com/psimaker/vaultsync/issues/199)).
- Buttons and links in the app's color use a deeper teal in light mode, which meets WCAG AA contrast ([#208](https://github.com/psimaker/vaultsync/issues/208)).
- A vault's Location reads "On My iPhone › App Folder › Notes" instead of calling Obsidian's folder "Documents" ([#307](https://github.com/psimaker/vaultsync/issues/307)).
- Icons no longer touch the text beside them at the largest text sizes ([#209](https://github.com/psimaker/vaultsync/issues/209)).
- "Background Sync Found No Vaults" goes away once VaultSync reads your vaults after that background run ([#210](https://github.com/psimaker/vaultsync/issues/210)).
- Hub and device names drop line separators, direction marks, and control characters, so a name can no longer break a line or move an address ([#292](https://github.com/psimaker/vaultsync/issues/292)).
- `vaultsync-hub pair` shows each Hub's address before its name ([#292](https://github.com/psimaker/vaultsync/issues/292)).
- `vaultsync-hub pair` prints a Hub's error message as one line of at most 300 bytes without control characters ([#319](https://github.com/psimaker/vaultsync/issues/319)).
- The Hub reports a vault as empty only when it can confirm it; otherwise VaultSync for Mac and Linux and `vaultsync-hub pair` refuse to merge files into it ([#214](https://github.com/psimaker/vaultsync/issues/214)).
- `vaultsync-hub status` and `vault list` show "unknown" for a vault the Hub cannot confirm as empty, and "1 file" instead of "1 files" ([#223](https://github.com/psimaker/vaultsync/issues/223)).
- `vaultsync-hub pair` asks which Hub printed the code when several answer, instead of trying the code on each ([#204](https://github.com/psimaker/vaultsync/issues/204)).
- A rare timing error when sync stops while Syncthing is still checking the network is fixed ([#152](https://github.com/psimaker/vaultsync/issues/152)).

### Security

- VaultSync, the Hub, and VaultSync for Mac and Linux are built with Go 1.26.11, which fixes vulnerabilities in net/http, net/textproto, crypto/tls, crypto/x509, and os.
- The notification helper gets the Go 1.26.11 security fixes with its next release.
- Syncthing in VaultSync uses `golang.org/x/net` 0.60.0, which fixes vulnerabilities in its HTTP library.

## [2.1.0] — 2026-09-30

### Added

- VaultSync Hub is a self-hosted server you install with `curl -fsSL https://vaultsync.eu/setup.sh | sh`; computers pair with it by a short code, VaultSync on iPhone by device ID.
- The Hub runs its own Syncthing, which keeps unlimited conflict copies and 30 days of versions and sends no usage reports.
- The Hub keeps vaults from overlapping, never creates one over existing files without `vault adopt`, and never changes a folder's path or deletes anything.
- Hub pairing codes expire after 24 hours and lock after five wrong attempts, and the pairing port answers only private, loopback, and link-local addresses.

### Changed

- Devices keep conflict copies up to Syncthing's own limit, and the Hub keeps every conflict copy and 30 days of versions for recovering lost edits ([#150](https://github.com/psimaker/vaultsync/issues/150), [#167](https://github.com/psimaker/vaultsync/issues/167), [#168](https://github.com/psimaker/vaultsync/issues/168), [#169](https://github.com/psimaker/vaultsync/issues/169)).

### Fixed

- A share is no longer accepted when its offer cannot be read, which created a local vault that no device shares ([#182](https://github.com/psimaker/vaultsync/issues/182)).
- Sync Filters says the filters are unavailable when `.stignore` cannot be read, instead of showing no filters ([#182](https://github.com/psimaker/vaultsync/issues/182)).
- Vaults with a long deletion history on the server no longer lose their connection over and over while devices compare file lists ([#185](https://github.com/psimaker/vaultsync/issues/185), [#135](https://github.com/psimaker/vaultsync/issues/135)).
- VaultSync notices when Syncthing stops on its own, restarts it once, and shows why it stopped instead of "Ready" ([#181](https://github.com/psimaker/vaultsync/issues/181)).
- Opening the app while a background run stops Syncthing starts a fresh one, instead of attaching to the one that is stopping ([#183](https://github.com/psimaker/vaultsync/issues/183)).
- Conflicting notes over 1 MB are no longer loaded for comparison, so they no longer freeze the app ([#184](https://github.com/psimaker/vaultsync/issues/184)).

## [2.0.2] — 2026-08-27

### Changed

- The privacy policy describes Controlled Diagnostics as available in VaultSync 2.0.0 and later, and started only by explicit pairing and checks ([#149](https://github.com/psimaker/vaultsync/issues/149)).

### Fixed

- Conflicting Obsidian settings in `.obsidian` wait for your decision instead of being resolved by modification time ([#145](https://github.com/psimaker/vaultsync/issues/145)).
- Keep Both no longer overwrites an existing conflict copy ([#144](https://github.com/psimaker/vaultsync/issues/144)).
- Resolving a conflict no longer overwrites a temporary file next to the note ([#143](https://github.com/psimaker/vaultsync/issues/143)).
- Folder access stays intact when you reconnect the Obsidian folder or sync in the background, and a failed folder switch keeps the previous folder ([#147](https://github.com/psimaker/vaultsync/issues/147)).
- Background sync reports success only after every vault is fully up to date, and failure when Syncthing stops, the run expires, or a vault fails ([#146](https://github.com/psimaker/vaultsync/issues/146)).
- Push and Cloud Relay registration details survive a failed secure-storage update ([#148](https://github.com/psimaker/vaultsync/issues/148)).
- Cloud Relay no longer continues from malformed saved device IDs and reports that provisioning did not complete ([#161](https://github.com/psimaker/vaultsync/issues/161)).

### Security

- Syncthing in VaultSync is built with Go 1.26.6, which includes standard-library security fixes.
- The notification helper gets the Go 1.26.6 security fixes with its next release.

## [2.0.1] — 2026-07-22

### Fixed

- Your device identity no longer changes after a crash or a failed start; VaultSync reports the error instead of creating a new identity ([#135](https://github.com/psimaker/vaultsync/issues/135)).

### Security

- Syncthing in VaultSync uses `golang.org/x/text` 0.39.0, which fixes a denial-of-service issue in Unicode normalization ([GO-2026-5970](https://pkg.go.dev/vuln/GO-2026-5970)).

## [2.0.0] — 2026-07-15

### Added

- Controlled Diagnostics checks upload and download with your server's notification helper after QR pairing, a one-time setup of the `VaultSync Diagnostics` folder, and your consent ([#125](https://github.com/psimaker/vaultsync/issues/125), [#126](https://github.com/psimaker/vaultsync/issues/126), [#127](https://github.com/psimaker/vaultsync/issues/127), [#128](https://github.com/psimaker/vaultsync/issues/128)).
- Controlled Diagnostics creates, pairs, or changes nothing without explicit steps, and older notification helpers report it as unavailable ([#125](https://github.com/psimaker/vaultsync/issues/125), [#126](https://github.com/psimaker/vaultsync/issues/126), [#127](https://github.com/psimaker/vaultsync/issues/127), [#128](https://github.com/psimaker/vaultsync/issues/128)).
- Relay Diagnostics can run a check, on your tap, that shows whether files arrive from each server, without writing or rescanning anything.
- The Cloud Relay screen shows which step is still waiting: your server, the relay, or the wake-up on this iPhone ([#91](https://github.com/psimaker/vaultsync/issues/91)).

### Changed

- The notification helper's logs no longer contain device IDs, folder IDs, URLs, config paths, or server response bodies.
- Synchronization diagnostics keep no raw identifiers, paths, or server responses, and Syncthing's unfiltered logging is off.
- Background sync counts as having received data only when a file actually arrives, not when a vault merely reports "up to date".
- Cloud Relay subscribers are registered again for every known server after the update, without repeating setup or changing vaults.
- When the App Store cannot confirm a Cloud Relay subscription, VaultSync sends no registration and offers Restore Purchases.
- The privacy policy lists the StoreKit data and timestamps the relay keeps, and explains its last-signal timestamp.
- The privacy policy explains where a future `VaultSync Diagnostics` folder would be visible and that copies of it may outlive its cleanup.

## [1.8.2] — 2026-07-11

### Added

- The server setup screen has an "Already ran it and nothing happened?" section with the helper's `--doctor` self-check and a link to troubleshooting ([#91](https://github.com/psimaker/vaultsync/issues/91)).

### Changed

- If plans fail to load, the Cloud Relay picker offers Try Again and reloads when you return to the tab ([#96](https://github.com/psimaker/vaultsync/issues/96)).
- A purchase waiting for Ask to Buy approval shows "Waiting for approval" and activates once approved ([#96](https://github.com/psimaker/vaultsync/issues/96)).
- Restore Purchases shows an error when it fails and "No Purchases Found" when it finds nothing ([#96](https://github.com/psimaker/vaultsync/issues/96)).
- Failed App Store verification and push registration errors are explained, with the actual fix ([#96](https://github.com/psimaker/vaultsync/issues/96)).
- After you add a device, VaultSync explains the confirmation step on your computer ([#95](https://github.com/psimaker/vaultsync/issues/95)).
- Vaults created in Obsidian are detected when you return to the app, without a restart ([#95](https://github.com/psimaker/vaultsync/issues/95)).
- Picking an iCloud Drive folder warns about placeholder files, and the QR scanner explains when the camera cannot start ([#95](https://github.com/psimaker/vaultsync/issues/95)).
- The status header opens the setup checklist while setup is unfinished, and a refused share alerts once per reason ([#95](https://github.com/psimaker/vaultsync/issues/95)).

### Fixed

- A vault counts as synced only while a device sharing it is connected, so an empty vault with an offline peer shows "Waiting for first sync" ([#94](https://github.com/psimaker/vaultsync/issues/94)).
- An invalid, duplicate, or own device ID gets an explanation of how to fix it, and QR codes not from Syncthing are rejected at once ([#93](https://github.com/psimaker/vaultsync/issues/93)).
- Your first shared vault is accepted while the setup screen is still open, with the same safety checks ([#92](https://github.com/psimaker/vaultsync/issues/92)).

### Security

- Syncthing in VaultSync uses Go 1.26.5, which fixes a TLS issue that sync connections reach ([GO-2026-5856](https://pkg.go.dev/vuln/GO-2026-5856)), and `golang.org/x/crypto` 0.52.0 ([#80](https://github.com/psimaker/vaultsync/issues/80)).
- The notification helper gets the Go 1.26.5 fix with its next release.

## [1.8.1] — 2026-07-08

### Added

- Vaults that do not sync yet appear in the vault list as inactive rows that explain the missing step ([#79](https://github.com/psimaker/vaultsync/issues/79)).

### Fixed

- A leftover `.obsidian` folder no longer makes VaultSync treat your Obsidian folder as a single vault and sync a share into it ([#79](https://github.com/psimaker/vaultsync/issues/79)).

## [1.8.0] — 2026-07-07

### Added

- "Choose Vault…" on a pending share lets you pick an empty vault or name a new folder, and refuses one that overlaps another vault ([#52](https://github.com/psimaker/vaultsync/issues/52), [#45](https://github.com/psimaker/vaultsync/issues/45)).
- VaultSync remembers a location picked with "Choose Vault…" when you remove the vault and accept its share again ([#52](https://github.com/psimaker/vaultsync/issues/52)).

### Changed

- A vault you remove stays removed: its returning share waits under Pending Shares until you accept it ([#52](https://github.com/psimaker/vaultsync/issues/52)).
- The status header says "Action Needed" when something waits for you, and "Ready" only when VaultSync can accept a share ([#66](https://github.com/psimaker/vaultsync/issues/66)).
- VaultSync asks for notification permission after your first completed sync, with a card that explains it first ([#69](https://github.com/psimaker/vaultsync/issues/69)).
- Onboarding links to the guide for sharing a vault from your computer, and its last button reads "Finish Setup Later" until setup is done ([#69](https://github.com/psimaker/vaultsync/issues/69)).
- Tapping a Cloud Relay plan only selects it; the purchase starts from the Subscribe button ([#70](https://github.com/psimaker/vaultsync/issues/70)).

### Fixed

- A share no longer syncs into a folder that already holds files without your confirmation, in a dialog that names what will be combined ([#54](https://github.com/psimaker/vaultsync/issues/54)).
- Shares are not accepted while VaultSync is still checking vault locations after launch, so a share cannot take a vault's folder ([#56](https://github.com/psimaker/vaultsync/issues/56)).
- The merge, removal, and conflict confirmations show a visible Cancel button on iOS 26 ([#64](https://github.com/psimaker/vaultsync/issues/64)).
- Waiting shares are retried right after you reconnect the Obsidian folder ([#53](https://github.com/psimaker/vaultsync/issues/53)).
- Opening the app during a background sync attaches to the running Syncthing instead of showing it stopped or stopping it ([#60](https://github.com/psimaker/vaultsync/issues/60)).
- Setup no longer shows a "sync already running" error when a background wake-up started Syncthing ([#61](https://github.com/psimaker/vaultsync/issues/61)).
- The status no longer shows "Ready" while Syncthing is stopped; VaultSync restarts it once and explains if it stops again ([#61](https://github.com/psimaker/vaultsync/issues/61)).
- The "vault folder was moved or deleted" error explains in your language how to recover, and no longer offers a rescan that cannot help ([#65](https://github.com/psimaker/vaultsync/issues/65)).
- The widget shows "Needs Attention" while something waits for you, instead of a green check ([#73](https://github.com/psimaker/vaultsync/issues/73), [#66](https://github.com/psimaker/vaultsync/issues/66)).
- Background syncs no longer replace the widget's "Needs Attention" with a green check, and a failed background sync shows "Needs Attention" ([#76](https://github.com/psimaker/vaultsync/issues/76)).
- The widget keeps its vault and file counts after a background sync, and a failed run keeps the last real sync time ([#76](https://github.com/psimaker/vaultsync/issues/76)).
- The widget no longer flashes "Syncing" after a sync completes ([#77](https://github.com/psimaker/vaultsync/issues/77)).
- The warning amber meets WCAG contrast in light mode, and Increase Contrast deepens all status colors ([#68](https://github.com/psimaker/vaultsync/issues/68)).
- The green status color meets WCAG contrast in light mode ([#74](https://github.com/psimaker/vaultsync/issues/74)).
- Onboarding titles wrap instead of being cut off at large text sizes ([#67](https://github.com/psimaker/vaultsync/issues/67)).
- A parked share's button reads "Review and Accept", a synced vault shows "Up to Date" instead of "Idle", and alerts have descriptive titles ([#71](https://github.com/psimaker/vaultsync/issues/71)).

## [1.7.2] — 2026-07-07

### Fixed

- A new vault can no longer end up inside an existing vault when the selected folder is itself a vault ([#45](https://github.com/psimaker/vaultsync/issues/45)).
- Vaults that 1.7.1 already nested are paused once, with a "One Vault Is Nested Inside Another" prompt and the recovery steps.
- Selecting a different Obsidian folder no longer tries to re-point vaults that still sync.
- Selecting a single vault as the Obsidian folder explains at once that more vaults need the folder that contains them.

## [1.7.1] — 2026-06-15

### Changed

- Devices on the same Wi-Fi are found directly through Syncthing's multicast local discovery.

### Fixed

- Several vaults from one server no longer merge into the same folder; each vault syncs into a folder of its own ([#45](https://github.com/psimaker/vaultsync/issues/45)).
- Vaults that 1.6.0 or 1.7.0 already merged are paused once, with a prompt that explains how to separate them ([#45](https://github.com/psimaker/vaultsync/issues/45)).
- Editing one sync filter keeps the order of the others in `.stignore`.
- Pasting several sync filters adds one pattern per line and skips blank lines and `//` comments ([#43](https://github.com/psimaker/vaultsync/issues/43)).

## [1.7.0] — 2026-06-12

### Added

- Conflicts inside `.obsidian/` are resolved automatically by keeping the newest version; note conflicts still wait for you, and Settings → Conflicts turns this off.

### Changed

- The server setup screen leads with the one-line installer and moves the manual `docker run` path into an advanced section.
- The issue banner, vault badges, and notifications count conflicted files, not conflict copies.
- VaultSync asks for Local Network permission and dials each device's last known address at once, so it reconnects faster after a cold start.
- Syncthing retries failed connections every second while starting, so the relay fallback starts sooner.
- Reconnecting after a cold start shows "Connecting to devices…" instead of a warning, and an absent device reads as a gray "Offline".
- No connection problem is reported for 60 seconds after a cold start.
- Launch is smoother because Syncthing's startup work no longer runs on the UI thread.

## [1.6.0] — 2026-06-10

### Added

- Cloud Relay server setup is one line, `curl -fsSL https://vaultsync.eu/notify.sh | sh`, which runs the helper with Docker or as a service; `--dry-run` previews it.
- Every `notify-v*` release ships `vaultsync-notify` binaries for Linux, macOS, and Windows with a `SHA256SUMS` file.
- When the notification helper cannot read `config.xml`, the error names the file's owner and the exact `-u uid:gid` flag to use.
- The notification helper re-sends a wake-up every 6 hours while a device still needs data; `STALE_RETRIGGER_SECONDS` changes the interval, and `0` turns it off.
- VaultSync schedules a longer background sync that iOS runs while the iPhone charges on a network, typically overnight.
- Relay Diagnostics counts the wake-ups received in the last 7 days, stored only on your device, and warns when Low Power Mode defers them.
- A new guide shows a Shortcuts automation that opens VaultSync whenever you leave Obsidian, so your edits reach the server seconds later.

### Changed

- The Cloud Relay offer after your first sync appears as a card on the Sync tab instead of switching tabs.
- The home screen's Cloud Relay hints, errors, and Obsidian prompt use the app's standard cards, and every error card has an action button.
- Empty vault and device lists show guidance and an Add Device button, which moved to the Devices tab's navigation bar.
- Setup checklist steps with an in-app fix carry a button that leads there.
- Action buttons meet the 44 pt touch-target minimum, renaming a device confirms the save, and the widget's last-sync time has a VoiceOver label.
- The relay specification no longer lists a free self-hosted relay as planned, and explains why Apple's push service rules it out.

## [1.5.1] — 2026-06-01

### Added

- Cloud Relay activates itself: VaultSync registers your devices, and the helper sends one wake-up when it starts to confirm activation.
- The Cloud Relay screen shows "not active yet", "active", or "went quiet", and a card reaches subscribers whose server never woke their iPhone.
- `vaultsync-notify` reads the Syncthing API key and address from `config.xml`, so server setup no longer asks for an API key.

### Changed

- Applying the default sync filters reads and merges `.stignore` first and refuses to write when it cannot read it, so a read error cannot overwrite your filters.

### Fixed

- A vault stuck on "VaultSync cannot access this folder" after iOS moved the app's storage recovers on the next start ([#25](https://github.com/psimaker/vaultsync/issues/25)).
- After a restore or migration, reconnecting the Obsidian folder once brings every vault back onto its existing data, with no new download ([#25](https://github.com/psimaker/vaultsync/issues/25)).
- A vault that still cannot be reached offers "Remove this vault", and every vault's screen has a Remove Vault action ([#25](https://github.com/psimaker/vaultsync/issues/25)).

## [1.5.0] — 2026-05-31

### Added

- A new design with one accent color, status colors for light and dark mode, and shared components across the app and the widget.
- The home screen has Sync, Devices, and Cloud Relay tabs under a status header.
- Onboarding steps start the real task, such as choosing the Obsidian folder or pairing a device, and turn green when done.
- A Set Up Your Server screen explains the Cloud Relay helper and offers a one-line command with the relay URL filled in.
- Cloud Relay is available as a yearly subscription besides the monthly one.
- After your first sync, VaultSync offers Cloud Relay, and the home screen shows non-subscribers an upgrade row.

### Changed

- Conflict buttons always confirm before changing files; before, Keep Both applied without asking.
- Cloud Relay has its own tab with the subscription, server setup, delivery status, and diagnostics.
- Every sync state pairs an icon and a label with its color, for VoiceOver and color-blind users.
- The home screen lists your Obsidian vaults, and the vault rescan shows the real scan state.
- Cloud Relay shows "waiting for your server" until a wake-up arrives, instead of "ready" after you subscribe.
- The monthly Cloud Relay price is higher, and the app shows the App Store price for your storefront.
- The relay checks the App Store transaction with Apple, so an expired or cancelled subscription stops receiving wake-ups.

### Fixed

- The notification helper no longer restarts in a loop when the relay rejects an inactive subscription.
- The widget shows "needs attention" for an unknown status instead of a green check, and has VoiceOver labels.
- German, Spanish, and Simplified Chinese translations cover all new strings, with earlier errors corrected.
- An iPhone and an iPad on the same server both receive Cloud Relay wake-ups.

## [1.4.0] — 2026-05-30

### Added

- Settings → Notifications can turn off the conflict banner without affecting Cloud Relay or background sync ([#10](https://github.com/psimaker/vaultsync/issues/10)).
- Settings offers two optional one-time contributions, which unlock nothing.
- VaultSync and its widget are available in Spanish.

### Changed

- The Cloud Relay price appears once, in your App Store currency, instead of beside a fixed US dollar amount.
- The Support and Cloud Relay texts are clearer, and the German, Spanish, and Chinese translations are more consistent.

### Fixed

- The conflict notification replaces itself instead of repeating, alerts only when the count grows, and clears when the last conflict is resolved ([#10](https://github.com/psimaker/vaultsync/issues/10)).
- Turning off notifications no longer makes Cloud Relay look broken in diagnostics ([#10](https://github.com/psimaker/vaultsync/issues/10)).
- Two background wake-ups at the same time no longer interrupt each other's sync, and a folder in an error state no longer causes "Background Sync Timed Out".
- The conflict notification is translated into German and Simplified Chinese.

## [1.3.2] — 2026-05-23

### Fixed

- "Always skip on this iPhone" also ignores future conflict copies of the file and removes existing ones, so the conflict no longer returns ([#8](https://github.com/psimaker/vaultsync/issues/8)).
- After you return to the app, the status reads "Reconnecting…" for up to 30 seconds instead of warning that a device is disconnected.

## [1.3.1] — 2026-05-17

### Changed

- The home screen drops the large navigation title.
- The device list shows only names; a device's ID is on its detail screen.
- Cloud Relay settings show only devices that need provisioning, and Retry Provisioning moved to Relay Diagnostics.
- Settings → This Device keeps the Copy Device ID button and drops the ID display.

### Fixed

- Tapping Resolve Conflicts no longer also opens Safari ([#6](https://github.com/psimaker/vaultsync/issues/6)).
- Sync Issue titles are translated into German and Simplified Chinese.

## [1.3.0] — 2026-05-11

### Added

- Pull down on the vault list to sync right away.
- Returning to VaultSync after more than five seconds starts a fresh scan of your vaults.

### Changed

- The fallback rescan runs every minute instead of every hour; vaults with a custom interval keep it.

## [1.2.0] — 2026-05-09

### Added

- Each vault has a Sync Filters screen with preset groups such as Workspace state, Trash, Git repository, and `.DS_Store`.
- Sync Filters shows the size and file count of heavy folders such as `.git` and `node_modules`.
- "Always skip on this iPhone" in the conflict resolver adds the file to the vault's ignore list.
- The first time you open a vault, a sheet suggests the recommended filters and the heavy folders to skip.
- A custom patterns editor takes free-form `.stignore` patterns.
- Sync Filters is available in English, German, and Simplified Chinese.

### Changed

- Existing vaults keep their `.stignore` lines, and Sync Filters shows the matching presets as active.

## [1.1.0] — 2026-04-22

### Added

- Onboarding and setup status are available in English, German, and Simplified Chinese.

### Changed

- First-run onboarding is a short two-screen introduction, and setup happens on the home screen.
- Settings opens a live Setup Status view instead of the old setup guide.
- Setup Status shows vault syncing as needing attention until a vault is active, not when a share is only pending.
- Discovery controls are removed from Settings; discovery stays on.
- The documentation names iOS and iPadOS 18 as the minimum, with continued background processing on iOS 26 and later.

## [1.0.2] — 2026-04-12

### Changed

- Relay Diagnostics no longer shows the temporary debug timeline; detailed tracing stays in the app's logs.
- The documentation says that Cloud Relay wakes the iPhone when the server changes, while iPhone-to-server sync is most reliable with VaultSync open.

### Fixed

- Accepting a share no longer creates an extra folder when the selected folder is a vault or matches the share's name.
- Cloud Relay pushes start a sync even after iOS has suspended VaultSync.
- Edits made directly on the server wake the iPhone again.
- If a push brings no sync activity, VaultSync restarts Syncthing and retries within the same background time.
- Going to the background gives pending sync work up to about 30 seconds to finish.
- Background sync waits until files are downloaded before it stops Syncthing.
- VaultSync re-registers with the relay every 6 hours and when Relay Diagnostics opens, which restores pushes after a relay reset.
- Pushes stay deliverable for an hour while the iPhone is briefly unreachable.
- The notification helper sends one wake-up per change instead of several.

## [1.0.1] — 2026-04-11

### Added

- `.Trash`, `.obsidian/workspace.json`, and `.obsidian/workspace-mobile.json` are added to `.stignore` automatically to prevent common conflicts.
- VaultSync registers with Cloud Relay again when iOS changes its push token, and checks the registration every 24 hours.
- The relay removes push tokens that Apple rejects.

### Changed

- The home screen's activity section is a single link to the activity timeline.

### Fixed

- Accepted shares ignore file permissions like manually added folders, which fixes `chmod: operation not permitted` errors with Syncthing in Docker.

## [1.0.0] — 2026-04-07

### Added

- Syncthing 2.x runs inside VaultSync.
- A five-step setup checklist with QR code pairing guides the first setup.
- VaultSync syncs your Obsidian vault folders directly.
- A conflict resolver compares versions with side-by-side Markdown diffs.
- Cloud Relay, an optional subscription, wakes VaultSync through push notifications when your server has changes.
- `vaultsync-notify` runs in Docker beside Syncthing on your home server.
- A sync activity timeline shows what happened.
- A sync issues panel explains each issue and how to fix it.
- Relay diagnostics and health checks are available.
- VaultSync syncs with Background Refresh and continued background processing.
- VoiceOver and Dynamic Type are fully supported.
- VaultSync is open source under MPL-2.0.
