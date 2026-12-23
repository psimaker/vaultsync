# Changelog: VaultSync for Mac and Linux

This file covers VaultSync for Mac and Linux: the `vaultsync` command, VaultSync for Mac and the menu-bar app, released as `desktop-vX.Y.Z`, and the setup link's **1) Obsidian device** path. VaultSync for iPhone and iPad, the notification helper, and the Hub's setup are in the [main changelog](../CHANGELOG.md), and the Hub's program in the [Hub changelog](../hub/CHANGELOG.md).

## [Unreleased]

### Changed

- VaultSync for Mac needs macOS 13 or later; version 0.4.0 is the last that runs on macOS 12 ([#648](https://github.com/psimaker/vaultsync/pull/648)).
- VaultSync for Mac and Linux is built with Go 1.27.5 ([#648](https://github.com/psimaker/vaultsync/pull/648)).
- On macOS 12, the setup link stops with the reason before any download, and names the command that sets up a vault with an installed VaultSync for Mac ([#649](https://github.com/psimaker/vaultsync/pull/649)).

## [0.4.0] — 2026-12-14

### Changed

- VaultSync installs Syncthing 2.2.0, and an update through the setup link moves an installed 2.1.6 or 2.1.7 to it.
- Once Syncthing 2.2.0 is set up, VaultSync 0.3.0 no longer sets up or runs Syncthing on this computer and says to run the setup link.

### Fixed

- VaultSync no longer installs or starts Syncthing over data it may not belong to, which could bring back notes your other devices deleted ([#276](https://github.com/psimaker/vaultsync/issues/276)).
- Where Syncthing's data may not belong to VaultSync, `setup`, the background service, and `vaultsync status` change nothing and say how to go on ([#276](https://github.com/psimaker/vaultsync/issues/276)).
- A missing Syncthing program beside its data is no longer reinstalled by itself ([#276](https://github.com/psimaker/vaultsync/issues/276)).
- A `vaultsync uninstall --remove-data` that stops midway can be finished by running it again ([#276](https://github.com/psimaker/vaultsync/issues/276)).
- An interrupted update through the setup link removes only the VaultSync for Mac it moved into place, never another app or file there ([#268](https://github.com/psimaker/vaultsync/issues/268)).
- The setup link no longer replaces a newer VaultSync for Mac with an older release, or a build that does not report its release ([#277](https://github.com/psimaker/vaultsync/issues/277)).
- From this release on, an older VaultSync no longer pairs or uninstalls beside a newer one; `pair` and `uninstall` change nothing and name the program to use ([#281](https://github.com/psimaker/vaultsync/issues/281)).
- From this release on, the menu-bar app of an older VaultSync says it is older and to run the setup link ([#281](https://github.com/psimaker/vaultsync/issues/281)).
- A background service whose new Syncthing cannot be downloaded keeps syncing with the unchanged Syncthing VaultSync installed before, if it is 2.1.6 or newer ([#267](https://github.com/psimaker/vaultsync/issues/267)).
- When a new Syncthing could not be downloaded, `vaultsync status` names the installed one and says how to retry ([#267](https://github.com/psimaker/vaultsync/issues/267)).
- A new vault's name is no longer cut at 64 bytes: up to 64 characters it reaches your Hub whole, and a longer name you type is refused ([#320](https://github.com/psimaker/vaultsync/issues/320)).
- A vault name from your Hub longer than 64 bytes, such as 22 Chinese characters, still shows shortened when you pair and when the setup link updates VaultSync ([#320](https://github.com/psimaker/vaultsync/issues/320)).
- `vaultsync setup` picks a free port before it starts Syncthing, so another program on the recorded port no longer stops it ([#413](https://github.com/psimaker/vaultsync/issues/413)).
- `vaultsync pair` says why it cannot reach Syncthing, such as a service that runs without it or one that is still starting ([#413](https://github.com/psimaker/vaultsync/issues/413)).
- VaultSync waits for a Syncthing an earlier run left behind, instead of starting a second one every ten seconds ([#419](https://github.com/psimaker/vaultsync/issues/419)).
- `vaultsync status` and the menu-bar icon say when a Syncthing left by an earlier run still holds VaultSync's folder, and `status` names the process to quit ([#419](https://github.com/psimaker/vaultsync/issues/419)).
- An earlier release's `uninstall --remove-data` keeps VaultSync's folder when it holds `engine-started.lock` or `start.lock`; you can remove that folder by hand ([#419](https://github.com/psimaker/vaultsync/issues/419), [#290](https://github.com/psimaker/vaultsync/issues/290)).
- Running the setup link again to update no longer asks for a pairing code on a computer that already syncs with a Hub ([#380](https://github.com/psimaker/vaultsync/issues/380)).
- Ctrl-C ends a question in `vaultsync setup`, `pair`, or `uninstall` at once ([#380](https://github.com/psimaker/vaultsync/issues/380)).
- `vaultsync start` no longer restarts a service that is still coming up, and says it is running only once VaultSync answers ([#290](https://github.com/psimaker/vaultsync/issues/290)).
- `vaultsync start` asks the running service which build it is, instead of comparing files, so it no longer misreports which build syncs ([#290](https://github.com/psimaker/vaultsync/issues/290), [#416](https://github.com/psimaker/vaultsync/issues/416)).
- Two `vaultsync start` commands at once no longer make one of them fail, and a start no longer brings back a service being uninstalled ([#290](https://github.com/psimaker/vaultsync/issues/290)).
- The menu-bar icon no longer holds clicks while VaultSync is slow to answer ([#290](https://github.com/psimaker/vaultsync/issues/290)).
- On Linux, the menu's Start VaultSync uses the VaultSync folder the menu was started with ([#290](https://github.com/psimaker/vaultsync/issues/290)).
- The menu no longer suggests `vaultsync start` when nothing can be started; it says to run the setup link ([#290](https://github.com/psimaker/vaultsync/issues/290)).
- `vaultsync pair` no longer writes bytes that the Hub's address sent outside an answer to the terminal or the service's log ([#323](https://github.com/psimaker/vaultsync/issues/323)).
- `vaultsync uninstall --remove-data` names a folder it cannot look into and says why, instead of reporting another disk ([#278](https://github.com/psimaker/vaultsync/issues/278)).
- On Linux, Pair a Vault… says when its dialog cannot open and suggests `vaultsync pair` in a terminal ([#478](https://github.com/psimaker/vaultsync/pull/478)).
- When there is nothing to choose, Pair a Vault… says why, and the menu keeps the message ([#478](https://github.com/psimaker/vaultsync/pull/478), [#381](https://github.com/psimaker/vaultsync/issues/381)).
- Longer messages in the menu take a few lines instead of one cut in the middle, and a pairing that ends without a window sends a notification ([#502](https://github.com/psimaker/vaultsync/pull/502)).
- On Linux, Pair a Vault… shows its dialogs in a session with the C locale, where `C.UTF-8` is installed ([#479](https://github.com/psimaker/vaultsync/issues/479)).
- The menu-bar app says why `kdialog` could not show a dialog on systems such as Arch ([#480](https://github.com/psimaker/vaultsync/issues/480)).
- `vaultsync setup` and `pair` say when Syncthing is migrating its database, instead of showing a decode error ([#448](https://github.com/psimaker/vaultsync/issues/448)).
- A settings change that Syncthing answers with its database-migration notice, or with any text where an empty answer is expected, no longer counts as made ([#448](https://github.com/psimaker/vaultsync/issues/448)).

### Security

- VaultSync now makes it much harder for another program on this computer to gain control of Syncthing while Syncthing is stopped ([#413](https://github.com/psimaker/vaultsync/issues/413), [#419](https://github.com/psimaker/vaultsync/issues/419)).
- Syncthing 2.2.0 fixes an issue in which a device you share a folder with could get data Syncthing recently sent from another folder ([release notes](https://github.com/syncthing/syncthing/releases/tag/v2.2.0)).
- VaultSync for Mac and Linux is built with Go 1.26.12, which includes the standard-library security fixes listed in the [main changelog](../CHANGELOG.md).

## [0.3.0] — 2026-11-19

### Added

- When VaultSync is not running, the menu-bar icon offers Start VaultSync, which does what `vaultsync start` does ([#248](https://github.com/psimaker/vaultsync/issues/248)).
- Pair a Vault… works on Linux with KDE's `kdialog` when `zenity` is not installed ([#249](https://github.com/psimaker/vaultsync/issues/249)).
- In Pair a Vault… with `kdialog`, the consent to sync a folder with files opens with Cancel selected, so Return alone never starts syncing ([#249](https://github.com/psimaker/vaultsync/issues/249)).
- When several Hubs answer, the menu lists them by name and sends the code only to the one you choose ([#250](https://github.com/psimaker/vaultsync/issues/250)).

### Changed

- VaultSync installs Syncthing 2.1.7, and an update through the setup link moves an installed 2.1.6 to it.
- Once Syncthing 2.1.7 is set up, VaultSync 0.2.0 no longer runs on this computer and says to run the setup link.
- Syncthing 2.1.7 brings eight fixes, among them that bad data from another device ends that connection instead of stopping Syncthing ([release notes](https://github.com/syncthing/syncthing/releases/tag/v2.1.7)).

### Fixed

- With `--create`, a name that matches an existing Hub vault once cleaned no longer sends that vault an empty folder ([#292](https://github.com/psimaker/vaultsync/issues/292)).
- On macOS 11 and older, the setup link says that VaultSync for Mac needs macOS 12 or newer ([#269](https://github.com/psimaker/vaultsync/issues/269)).
- `vaultsync pair` shows a Hub's address before its name, and names drop line separators, direction marks, and control characters ([#292](https://github.com/psimaker/vaultsync/issues/292)).
- A Hub's error message is shown as one line of at most 300 bytes, in the terminal and in the menu ([#319](https://github.com/psimaker/vaultsync/issues/319)).
- On Linux, names in the pairing dialogs show as written, and long lines wrap ([#249](https://github.com/psimaker/vaultsync/issues/249)).
- **Return alone chooses no vault in the Linux list**: the list opens on a row that chooses nothing ([#249](https://github.com/psimaker/vaultsync/issues/249)).

### Security

- VaultSync for Mac and Linux is built with Go 1.26.11, which carries the standard-library security fix listed in the [main changelog](../CHANGELOG.md).

## [0.2.0] — 2026-11-05

### Added

- On a Mac, the setup link installs VaultSync for Mac in Applications, which runs the background service and opens the menu-bar icon at login ([#254](https://github.com/psimaker/vaultsync/issues/254)).
- An update replaces VaultSync for Mac only once the new app runs, and puts the old one back if it stops halfway ([#254](https://github.com/psimaker/vaultsync/issues/254)).
- Moving VaultSync for Mac out of Applications stops syncing until it is back, and `vaultsync status` says so ([#254](https://github.com/psimaker/vaultsync/issues/254)).
- `vaultsync uninstall` also quits the menu-bar icon and removes its start at login ([#254](https://github.com/psimaker/vaultsync/issues/254)).
- The setup link never replaces an app named "VaultSync for Mac" that is not VaultSync's own ([#254](https://github.com/psimaker/vaultsync/issues/254)).
- A menu-bar icon for Mac and Linux shows the sync state, lists your Hub and vaults, pauses and resumes syncing, and pairs vaults ([#176](https://github.com/psimaker/vaultsync/issues/176)).
- On Linux the menu-bar app is `vaultsync-tray_linux_<arch>`, which you start yourself; its dialogs need `zenity` ([#176](https://github.com/psimaker/vaultsync/issues/176)).
- `vaultsync pause` and `vaultsync resume` pause and resume syncing with your Hub without stopping the service ([#176](https://github.com/psimaker/vaultsync/issues/176)).

### Changed

- `--create` refuses a name your Hub already uses for a vault, instead of downloading that vault into the folder ([#176](https://github.com/psimaker/vaultsync/issues/176), [#228](https://github.com/psimaker/vaultsync/issues/228)).
- `vaultsync uninstall --remove-data` refuses before it removes the service while VaultSync is in use, and lists what it removed and kept ([#176](https://github.com/psimaker/vaultsync/issues/176)).
- VaultSync for Mac is signed with a Developer ID and notarized, so macOS permissions carry over to later releases ([#222](https://github.com/psimaker/vaultsync/issues/222)).
- A copy of VaultSync for Mac and Linux downloaded with a web browser runs instead of being blocked by macOS ([#222](https://github.com/psimaker/vaultsync/issues/222)).
- The setup link's **1) Obsidian device** installs VaultSync for Mac and Linux, checks it against `SHA256SUMS`, and never touches an existing Syncthing ([#213](https://github.com/psimaker/vaultsync/issues/213)).

### Fixed

- An older VaultSync no longer installs its older Syncthing over a newer one's data; it stops and says to run the setup link ([#264](https://github.com/psimaker/vaultsync/issues/264)).
- The menu-bar app says when macOS is asking for permission to open a vault, and a vault named like an app opens in the Finder ([#255](https://github.com/psimaker/vaultsync/issues/255)).
- `vaultsync status` says that the service waits for your login, instead of calling it stopped ([#232](https://github.com/psimaker/vaultsync/issues/232)).
- Running `vaultsync setup` again with the same flags succeeds instead of reporting a folder that overlaps itself ([#228](https://github.com/psimaker/vaultsync/issues/228)).
- The setup link works again instead of returning 404 ([#219](https://github.com/psimaker/vaultsync/issues/219)).

### Security

- VaultSync for Mac and Linux is built with Go 1.26.10, which includes the standard-library security fixes listed in the [main changelog](../CHANGELOG.md).

## [0.1.0] — 2026-10-06

### Added

- A folder with files syncs only after you agree, and only into a new, empty Hub vault shared with this computer alone ([#175](https://github.com/psimaker/vaultsync/issues/175)).
- Vaults in iCloud Drive, OneDrive, Dropbox, Google Drive, or Nextcloud are refused, because their placeholder files would sync as deletions ([#175](https://github.com/psimaker/vaultsync/issues/175)).
- VaultSync for Mac and Linux, the `vaultsync` command, installs a checksum-verified Syncthing 2.1.6 and runs it as a background service without administrator rights ([#175](https://github.com/psimaker/vaultsync/issues/175)).
- `vaultsync setup` pairs with your Hub by pairing code and offers your Obsidian vaults beside the vaults on your Hub ([#175](https://github.com/psimaker/vaultsync/issues/175)).
- An existing Syncthing is never touched, and its folders are never synced twice ([#175](https://github.com/psimaker/vaultsync/issues/175)).
- `vaultsync status`, `pair`, `stop`, `start`, and `uninstall` manage VaultSync, and `uninstall` always keeps your vaults ([#175](https://github.com/psimaker/vaultsync/issues/175)).
