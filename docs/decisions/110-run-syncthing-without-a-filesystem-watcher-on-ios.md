# 110 — Run Syncthing without a filesystem watcher on iOS

**Status.** Accepted.

**Context.** On iOS, Syncthing watches a folder with kqueue, which keeps one descriptor open for every watched file and directory. All vaults share the app's descriptor table: past about 10,000 files and directories in total, every open in the app failed and every vault stopped syncing. Folders VaultSync creates have `fsWatcherEnabled` set in `config.xml`. iOS has no other recursive watch: FSEvents is macOS-only, and a file presenter sees only coordinated writes.

**Decision.**

1. Fork patch 012 adds `model.FilesystemWatchersDisabled`: while it is set, every folder starts without a watcher whatever its configuration says, also after a pause or a restart.
2. The bridge sets it on iOS before Syncthing starts. The configuration is not changed, so nothing is migrated; a watcher enabled later is ignored on iOS.
3. Rescans find local changes: the folder's own, every 45 to 75 seconds; one when VaultSync comes to the foreground or is pulled to refresh, also during a sync; one when a background run finds Syncthing running, within the run's time; and one after each conflict action that changed a file.

Rejected:

- Rewriting `fsWatcherEnabled` at start: a migration of persisted state that a later change could not tell from a user's choice.
- A descriptor budget, or watching directories only: the limit on iOS is not measured, the watch set grows with the vault, and kqueue reports an edit in place only on the file's descriptor.
- Raising the limit: Go already raises it at start, and a vault outgrows any limit.

**Consequences.**

- An edit on the device while VaultSync stays in front, as in Split View on iPad, waits 45 to 75 seconds for the rescan, or for a pull to refresh, instead of about 10. A folder whose error clears waits for its timer too.
- Before it replaces or deletes a file, Syncthing compares its size and modification time with the index; an update that changes only metadata sets the modification time without that check, so an unscanned edit of the same size can go unseen.
- A Syncthing bump carries patch 012: `TestIssue635_AChangeWaitsForTheRescanAndTheConfigurationStays` fails when the switch no longer reaches a folder's start, and `TestIssue635_EveryUseOfTheWatcherSettingWasRead` when Syncthing uses the setting somewhere not yet read.
- Builds that leave the switch unset, as on macOS and Linux, watch as upstream.

**Links.** #635; decision 004.
