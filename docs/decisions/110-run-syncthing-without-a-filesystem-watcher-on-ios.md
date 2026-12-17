# 110 — Run Syncthing without a filesystem watcher on iOS

**Status.** Accepted.

**Context.** On iOS, Syncthing watches a folder with kqueue (`github.com/syncthing/notify`), which keeps one descriptor open for every watched file and directory. All vaults share the app's descriptor table: past about 10,000 files and directories in total, every open in the app failed and every vault stopped syncing. Folders VaultSync creates have `fsWatcherEnabled` set in `config.xml`. iOS has no other recursive watch: FSEvents is macOS-only, and a file presenter sees only coordinated writes.

**Decision.**

1. Fork patch 012 adds `model.FilesystemWatchersDisabled`: while it is set, every folder starts without a watcher whatever its configuration says, also after a pause or a change that restarts it.
2. The bridge sets it on iOS before Syncthing starts. The configuration is not changed, so nothing is migrated; a watcher enabled later is ignored on iOS.
3. Rescans find changes made on the device: the folder's own, every 45 to 75 seconds; one when VaultSync comes to the foreground; one when a background run finds Syncthing running, bounded by the run's time; and one after each conflict action that changed a file.

Rejected:

- Rewriting `fsWatcherEnabled` at start: a migration of persisted state, which a later change could not distinguish from a user's choice.
- A descriptor budget, or watching directories only: the limit on iOS is not measured, the watch set grows with the vault, and kqueue reports an edit in place only on the file's descriptor.
- Raising the limit: Go already raises it at start, and a vault outgrows any limit.

**Consequences.**

- An edit made on the device while VaultSync stays in front, as in Split View on iPad, waits 45 to 75 seconds for the rescan instead of about 10. After a folder's error clears, its next scan waits for the timer too. Changes from other devices are unaffected.
- Syncthing overwrites no unscanned change: before replacing or deleting a file, `scanIfItemChanged` compares its size, modification time and permissions with the index and rescans on a difference. VaultSync's folders ignore permissions; an edit that keeps size and modification time goes unseen.
- A Syncthing bump carries patch 012: `TestIssue635_AChangeWaitsForTheRescanAndTheConfigurationStays` fails when the switch no longer reaches a folder's start, and `TestIssue635_EveryUseOfTheWatcherSettingWasRead` when Syncthing uses the setting somewhere not yet read.
- Builds that leave the switch unset, as on macOS and Linux, watch as upstream.

**Links.** #635; decision 004.
