# Changelog: VaultSync for Mac and Linux

This file covers VaultSync for Mac and Linux: the `vaultsync` command, VaultSync for Mac and the menu-bar app, released as `desktop-vX.Y.Z`, and the setup link's **1) Obsidian device** path. VaultSync for iPhone and iPad, the notification helper, and the Hub's setup are in the [main changelog](../CHANGELOG.md), and the Hub's program in the [Hub changelog](../hub/CHANGELOG.md).

## [Unreleased]

### Fixed

- VaultSync no longer installs or starts Syncthing over data it may not belong to, which could bring back notes your other devices deleted (#276).
- In such a case `setup`, the background service, and `vaultsync status` change nothing and say how to go on (#276).
- A `vaultsync uninstall --remove-data` that stops midway can be finished by running it again (#276).
- An interrupted update through the setup link removes only the VaultSync for Mac it moved into place, never another app or file there (#268).
- The setup link no longer replaces a newer VaultSync for Mac with an older release, or a build that does not report its release (#277).
- An older VaultSync no longer pairs or uninstalls beside a newer one; `pair` and `uninstall` change nothing and name the program to use (#281).
- The menu-bar app of an older VaultSync says it is older and to run the setup link, instead of reporting damaged settings (#281).
- A background service whose new Syncthing cannot be downloaded keeps syncing with the one it has, instead of stopping every ten seconds (#267).
- `vaultsync status` names the installed Syncthing and says how to retry the download (#267).
- A name for a new vault reaches your Hub whole, up to 64 characters, or is refused, instead of being shortened without a word (#320).
- `vaultsync setup` picks a free port before it starts Syncthing, so another program on the recorded port no longer stops it (#413).
- `vaultsync pair` says why it cannot reach Syncthing, such as a service that runs without it or one that is still starting (#413).
- VaultSync waits for a Syncthing an earlier run left behind, instead of starting a second one every ten seconds (#419).
- `vaultsync status` and the menu-bar icon say when such a Syncthing still holds the folder, and `status` names the process to quit (#419).
- An earlier release's `uninstall --remove-data` keeps VaultSync's folder when it holds `engine-started.lock` or `start.lock`; you can remove that folder by hand (#419, #290).
- Running the setup link again to update no longer asks for a pairing code on a computer that already syncs with a Hub (#380).
- Ctrl-C ends a question in `vaultsync setup`, `pair`, or `uninstall` at once (#380).
- `vaultsync start` no longer restarts a service that is still coming up, and says it is running only once VaultSync answers (#290).
- `vaultsync start` asks the running service which build it is, instead of comparing files, so it no longer misreports which build syncs (#290, #416).
- Two `vaultsync start` commands at once no longer make one of them fail, and a start no longer brings back a service being uninstalled (#290).
- The menu-bar icon no longer holds clicks while VaultSync is slow to answer (#290).
- On Linux, the menu's Start VaultSync uses the VaultSync folder the menu was started with (#290).
- The menu no longer suggests `vaultsync start` when nothing can be started; it says to run the setup link (#290).
- `vaultsync pair` no longer writes bytes that the Hub's address sent outside an answer to the terminal or the service's log (#323).
- `vaultsync uninstall --remove-data` names a folder it cannot look into and says why, instead of reporting another disk (#278).
- On Linux, Pair a Vault… says when its dialog cannot open and suggests `vaultsync pair` in a terminal (#291).
- When there is nothing to choose, Pair a Vault… says why, and the menu keeps the message (#291, #381).
- Longer messages in the menu take a few lines instead of one cut in the middle, and a pairing that ends without a window sends a notification (#291).
- On Linux, Pair a Vault… shows its dialogs in a session with the C locale, where `C.UTF-8` is installed (#479).
- The menu-bar app says why `kdialog` could not show a dialog on systems such as Arch (#480).
- `vaultsync setup` and `pair` say when Syncthing is migrating its database, instead of showing a decode error (#448).
- A settings change that gets such a reply from Syncthing no longer counts as made (#448).

## [0.3.0] — 2026-11-19

### Added

- When VaultSync is not running, the menu-bar icon offers Start VaultSync, which does what `vaultsync start` does (#248).
- Pair a Vault… works on Linux with KDE's `kdialog` when `zenity` is not installed (#249).
- When several Hubs answer, the menu lists them by name and sends the code only to the one you choose (#250).

### Changed

- VaultSync installs Syncthing 2.1.7, and an update through the setup link moves an installed 2.1.6 to it.
- Once 2.1.7 is set up, a VaultSync from 0.2.0 no longer runs on this computer and says to run the setup link.
- Syncthing 2.1.7 brings eight fixes, among them that bad data from another device ends that connection instead of stopping Syncthing ([release notes](https://github.com/syncthing/syncthing/releases/tag/v2.1.7)).

### Fixed

- With `--create`, a name that matches an existing Hub vault once cleaned no longer sends that vault an empty folder (#292).
- On macOS 11 and older, the setup link says that VaultSync for Mac needs macOS 12 or newer (#269).
- `vaultsync pair` shows a Hub's address before its name, and names drop line separators, direction marks, and control characters (#292).
- A Hub's error message is shown as one line of at most 300 bytes, in the terminal and in the menu (#319).
- On Linux, names in the pairing dialogs show as written, and long lines wrap (#249).
- **Return alone chooses no vault in the Linux list**: the list opens on a row that chooses nothing (#249).

### Security

- VaultSync for Mac and Linux is built with Go 1.26.11, which carries the standard-library security fix listed in the [main changelog](../CHANGELOG.md).

## [0.2.0] — 2026-11-05

### Added

- On a Mac, the setup link installs VaultSync for Mac in Applications, which runs the background service and opens the menu-bar icon at login (#254).
- An update replaces VaultSync for Mac only once the new app runs, and puts the old one back if it stops halfway (#254).
- Moving VaultSync for Mac out of Applications stops syncing until it is back, and `vaultsync status` says so (#254).
- `vaultsync uninstall` also quits the menu-bar icon and removes its start at login (#254).
- A menu-bar icon for Mac and Linux shows the sync state, lists your Hub and vaults, pauses and resumes syncing, and pairs vaults (#176).
- On Linux the menu-bar app is `vaultsync-tray_linux_<arch>`, which you start yourself; its dialogs need `zenity` (#176).
- `vaultsync pause` and `vaultsync resume` pause and resume syncing with your Hub without stopping the service (#176).

### Changed

- `--create` refuses a name your Hub already uses for a vault, instead of downloading that vault into the folder (#176, #228).
- `vaultsync uninstall --remove-data` refuses before it removes the service while VaultSync is in use, and lists what it removed and kept (#176).
- VaultSync for Mac is signed with a Developer ID and notarized, so macOS permissions carry over to later releases (#222).
- A copy downloaded with a web browser runs instead of being blocked by macOS (#222).
- The setup link's **1) Obsidian device** installs VaultSync for Mac and Linux, checks it against `SHA256SUMS`, and never touches an existing Syncthing (#213).
- The setup link answers again instead of returning 404 (#219).

### Fixed

- An older VaultSync no longer installs its older Syncthing over a newer one's data; it stops and says to run the setup link (#264).
- The menu-bar app says when macOS is asking for permission to open a vault, and a vault named like an app opens in the Finder (#255).
- `vaultsync status` says that the service waits for your login, instead of calling it stopped (#232).
- Running `vaultsync setup` again with the same flags succeeds instead of reporting a folder that overlaps itself (#228).

### Security

- VaultSync for Mac and Linux is built with Go 1.26.10, which includes the standard-library security fixes listed in the [main changelog](../CHANGELOG.md).

## [0.1.0] — 2026-10-06

### Added

- A folder with files syncs only after you agree, and only into a new, empty Hub vault shared with this computer alone (#175).
- Vaults in iCloud Drive, OneDrive, Dropbox, Google Drive, or Nextcloud are refused, because their placeholder files would sync as deletions (#175).
- VaultSync for Mac and Linux, the `vaultsync` command, installs a checksum-verified Syncthing 2.1.6 and runs it as a background service without administrator rights (#175).
- `vaultsync setup` pairs with your Hub by pairing code and offers your Obsidian vaults beside the vaults on your Hub (#175).
- An existing Syncthing is never touched, and its folders are never synced twice (#175).
- `vaultsync status`, `pair`, `stop`, `start`, and `uninstall` manage it, and `uninstall` always keeps your vaults (#175).
