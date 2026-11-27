import Foundation
import Testing
@testable import VaultSync

/// A foreground sync while a vault's folder was gone raised the engine's
/// refusal to rescan it as the app's own error: "Configuration Error" and
/// the status "Error" beside the vault's own "Folder Path Missing" card, and
/// both stayed after the vault was reconnected and synced again, until the
/// next foreground sync (#374).
@Suite("A refused rescan of a vault whose folder cannot be reached is the vault's state (#374)")
struct Issue374ForegroundSyncErrorRuleTests {
    private func refusal(_ message: String, reason: String?, folderID: String = "vault-a") -> SyncthingManager.ForegroundSyncRefusal {
        SyncthingManager.ForegroundSyncRefusal(folderID: folderID, message: message, folderErrorReason: reason)
    }

    @Test("A refusal for a vault whose folder cannot be reached raises nothing app-wide")
    func pathErrorsRaiseNothing() {
        for reason in ["folder_path_missing", "permission_denied", "folder_path_invalid", "folder_path_unreadable"] {
            #expect(SyncthingManager.foregroundSyncError(refusals: [
                refusal("rescan: folder path missing", reason: reason),
            ]) == nil, "\(reason)")
        }
        #expect(SyncthingManager.foregroundSyncError(refusals: [
            refusal("rescan: folder path missing", reason: "folder_path_missing", folderID: "vault-a"),
            refusal("rescan: stat: permission denied", reason: "permission_denied", folderID: "vault-b"),
        ]) == nil)
    }

    @Test("Any other refusal is still raised, the last one asked")
    func otherRefusalsStillShow() {
        // The bridge's answer while no engine runs: no folder status.
        #expect(SyncthingManager.foregroundSyncError(refusals: [
            refusal("syncthing not running", reason: nil),
        ]) == "syncthing not running")
        // A folder in an error that is not about its directory.
        #expect(SyncthingManager.foregroundSyncError(refusals: [
            refusal("rescan: loading ignores: bad pattern", reason: "unknown_error"),
        ]) == "rescan: loading ignores: bad pattern")
        // A vault whose folder is gone does not hide another failure.
        #expect(SyncthingManager.foregroundSyncError(refusals: [
            refusal("rescan: database is locked", reason: "unknown_error", folderID: "vault-a"),
            refusal("rescan: folder path missing", reason: "folder_path_missing", folderID: "vault-b"),
        ]) == "rescan: database is locked")
        #expect(SyncthingManager.foregroundSyncError(refusals: [
            refusal("rescan: first", reason: nil, folderID: "vault-a"),
            refusal("rescan: second", reason: "folder_state_unavailable", folderID: "vault-b"),
        ]) == "rescan: second")
    }

    /// The Rescan alert maps each refusal on its own; the engine's "folder
    /// path missing" read as "VaultSync found a configuration problem."
    @Test("The engine's refusal for a gone folder reads as Folder Path Missing")
    func refusalReadsAsFolderPathMissing() throws {
        let raw = "rescan: folder path missing"
        let error = SyncUserError.from(rawMessage: raw, fallbackTitle: L10n.tr("Rescan Failed"))
        let card = SyncUserError.fromFolderStatus(reason: "folder_path_missing", message: raw)
        #expect(error.title == L10n.tr("Folder Path Missing"))
        #expect(error.message == card.message)
        #expect(error.remediation == card.remediation)
        #expect(error.category == card.category)
        #expect(error.technicalDetails == raw)
        let url = try #require(SyncUserError.troubleshootingURL(for: error))
        #expect(url.absoluteString.hasSuffix("#vault-folder-was-moved-or-deleted"))
    }
}

extension EngineBridgeSuites {
    /// #374 against the real engine, in the framework the app links.
    @Suite("A foreground sync over a vault whose folder is gone, against the real engine (#374)")
    struct Issue374ForegroundSyncPathErrorTests {

        /// A running engine with one vault that holds an indexed note — a
        /// folder with nothing in its index is a new one to the engine,
        /// which would make its directory again on its own (#338).
        @MainActor
        private final class Rig {
            let manager: SyncthingManager
            let folderID = "issue374-\(UUID().uuidString)"
            let sandbox: URL
            var own: URL { sandbox.appendingPathComponent("selected/Vault", isDirectory: true) }
            var moved: URL { sandbox.appendingPathComponent("moved-into/Vault", isDirectory: true) }

            init() async throws {
                TestSupport.resetSyncthingState()
                BackgroundSyncService.lifecycleLock.withLock { $0.releaseForeground() }
                #expect(SyncBridgeService.startSyncthing(configDir: TestSupport.syncthingConfigPath()) == nil)
                manager = SyncthingManager()
                #expect(manager.adoptRunningEngine())
                sandbox = FileManager.default.temporaryDirectory
                    .appendingPathComponent("issue374-\(UUID().uuidString)", isDirectory: true)
                #expect(SyncBridgeService.addFolder(id: folderID, label: "Vault", path: own.path) == nil)
                try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: own))
                SyncBridgeService.noteFolderStorage()
                try Data("# Note\n".utf8).write(to: own.appendingPathComponent("note.md"))
                try await scanUntilIndexed()
            }

            func tearDown() {
                manager.stop()
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: sandbox)
            }

            private func scanUntilIndexed() async throws {
                for _ in 0..<100 {
                    _ = SyncBridgeService.rescanFolder(folderID: folderID)
                    if let status = SyncBridgeService.getFolderStatus(folderID: folderID), status.localFiles == 1 {
                        return
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
                Issue.record("the folder never indexed its note")
            }

            /// The vault's folder moved in Files while VaultSync was away.
            func moveAway() throws {
                try FileManager.default.createDirectory(
                    at: moved.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try FileManager.default.moveItem(at: own, to: moved)
            }

            /// What "Reconnect to Obsidian" ends in: the folder re-pointed to
            /// where it was moved, and the engine syncing it there again.
            func reconnect() async throws {
                #expect(SyncBridgeService.setFolderPath(folderID: folderID, path: moved.path) == nil)
                for _ in 0..<100 {
                    if let status = SyncBridgeService.getFolderStatus(folderID: folderID),
                       status.state == "idle", status.localFiles == 1 {
                        return
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
                Issue.record("the re-pointed folder never went idle")
            }

            /// Waits until the manager's poll lists the vault as one whose
            /// folder cannot be reached: the card under Sync Issues.
            func waitUntilItsCardShows() async -> Bool {
                for _ in 0..<100 {
                    if manager.unreachableFolders.contains(where: { $0.id == folderID }) { return true }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                return false
            }
        }

        @MainActor
        @Test("The engine's refusal is the vault's card, and nothing stays after the reconnect")
        func foregroundSyncWithTheFolderGone() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            try rig.moveAway()

            // What the app keys on: the engine's answer and the vault's
            // status right after it.
            let answer = SyncBridgeService.rescanFolder(folderID: rig.folderID)
            #expect(answer == "rescan: folder path missing", "the engine answered: \(answer ?? "nothing")")

            await rig.manager.performForegroundSync()
            #expect(rig.manager.userError == nil, "raised: \(rig.manager.userError?.title ?? "") / \(rig.manager.error ?? "")")
            #expect(rig.manager.error == nil)
            #expect(await rig.waitUntilItsCardShows(), "the vault never got its own card")
            #expect(rig.manager.folderUserError(folderID: rig.folderID)?.title == L10n.tr("Folder Path Missing"))

            try await rig.reconnect()
            await rig.manager.performForegroundSync()
            #expect(rig.manager.userError == nil, "raised after the reconnect: \(rig.manager.userError?.title ?? "")")
            #expect(rig.manager.error == nil)
        }

        /// The engine refuses to scan a paused vault, and the refusal was
        /// raised as "Could Not Start Sync — VaultSync reported an unexpected
        /// error" whenever no other vault was asked (#473).
        @MainActor
        @Test("A paused vault is not asked to rescan, and raises nothing")
        func pausedVaultIsNotAsked() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            #expect(SyncBridgeService.setFolderPaused(folderID: rig.folderID, paused: true) == nil)

            await rig.manager.performForegroundSync()
            #expect(rig.manager.userError == nil, "raised: \(rig.manager.userError?.title ?? "") / \(rig.manager.error ?? "")")
            #expect(rig.manager.error == nil)

            await rig.manager.performForegroundSync(folderID: rig.folderID)
            #expect(rig.manager.userError == nil, "raised for the paused vault by its ID: \(rig.manager.error ?? "")")
        }
    }
}
