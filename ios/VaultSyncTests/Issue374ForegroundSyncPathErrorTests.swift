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

    /// The engine's two refusals of a folder's directory (#329, decision
    /// 084): the vault's own card speaks for it, and the folder goes on by
    /// itself once it is right, so an error raised app-wide would outlive it.
    @Test("A vault the engine refuses for its directory (#329) keeps its refused rescan on its own card")
    func directoryRefusalsRaiseNothing() {
        #expect(SyncthingManager.foregroundSyncError(refusals: [
            refusal("rescan: folder directory is not the directory this folder synced in", reason: "folder_not_its_directory"),
        ]) == nil)
        #expect(SyncthingManager.foregroundSyncError(refusals: [
            refusal("rescan: folder directory could not be checked: input/output error", reason: "folder_directory_unchecked"),
        ]) == nil)
        #expect(SyncthingManager.reasonsLeftToTheVaultsCard.isSuperset(of: [
            "folder_path_missing", "permission_denied", "folder_path_invalid", "folder_path_unreadable",
            "folder_not_its_directory", "folder_directory_unchecked",
        ]))
        // A vault whose marker is missing is not among them: its card and the
        // app-wide error say the same, and a rescan cannot help it.
        #expect(!SyncthingManager.reasonsLeftToTheVaultsCard.contains("unknown_error"))
    }

    private func status(_ state: String, reason: String? = nil) -> SyncBridgeService.FolderStatusPayload {
        SyncBridgeService.FolderStatusPayload(
            state: state, stateChanged: "2026-12-03T09:00:00Z", completionPct: 100,
            globalBytes: 0, globalFiles: 1, localBytes: 0, localFiles: 1,
            needBytes: 0, needFiles: 0, inProgressBytes: 0,
            errorReason: reason, errorMessage: nil, errorPath: nil, errorChanged: nil
        )
    }

    /// The engine answers the rescan before it records the refusal as the
    /// folder's error, so the first reads can still show the folder idle.
    @Test("The status is read again until the engine has recorded the refusal")
    func reReadsUntilTheRefusalIsRecorded() async {
        var reads = 0
        let reason = await SyncthingManager.folderErrorReason(afterRefusalOf: "vault-a", pause: .zero) { id in
            #expect(id == "vault-a")
            reads += 1
            return reads < 4 ? status("idle") : status("error", reason: "folder_path_missing")
        }
        #expect(reason == "folder_path_missing")
        #expect(reads == 4)
    }

    /// When the status shows no error within the reads — or there is no
    /// status at all — the refusal is raised app-wide, as before #374. For
    /// the engine's "folder path missing" a person then sees "Folder Path
    /// Missing" app-wide with the status "Error", until the next request
    /// that reaches a vault.
    @Test("The re-read gives up after its reads, and the refusal is raised app-wide as Folder Path Missing")
    func reReadGivesUp() async throws {
        var reads = 0
        let neverRecorded = await SyncthingManager.folderErrorReason(afterRefusalOf: "vault-a", pause: .zero) { _ in
            reads += 1
            return status("idle")
        }
        #expect(neverRecorded == nil)
        #expect(reads == 25)

        reads = 0
        let noEngine = await SyncthingManager.folderErrorReason(afterRefusalOf: "vault-a", pause: .zero) { _ in
            reads += 1
            return nil
        }
        #expect(noEngine == nil)
        #expect(reads == 1)

        let raw = "rescan: folder path missing"
        let raised = try #require(SyncthingManager.foregroundSyncError(refusals: [refusal(raw, reason: neverRecorded)]))
        #expect(raised == raw)
        #expect(SyncUserError.from(rawMessage: raised, fallbackTitle: L10n.tr("Could Not Start Sync")).title == L10n.tr("Folder Path Missing"))
    }

    /// The Rescan button on a vault's page, and Rescan for every vault: a
    /// vault whose card says a copy or another vault's folder was found in
    /// its place is refused with "folder path missing", and the message says
    /// what the card says, not "move the folder back or remove the vault".
    @Test("A refused rescan of a vault whose card says copy or overlap reads as that card")
    func rescanAlertSaysWhatTheCardSays() {
        let raw = "rescan: folder path missing"
        let copy = SyncUserError.folderIsACopy(explanation: "copy explanation")
        #expect(SyncUserError.forRefusedRescan(rawMessage: raw, vaultCard: copy) == copy)
        let overlap = SyncUserError.folderOverlapsAnotherFolder(explanation: "overlap explanation")
        #expect(SyncUserError.forRefusedRescan(rawMessage: raw, vaultCard: overlap) == overlap)

        // Any other card, or none: the refusal by its text.
        let gone = SyncUserError.fromFolderStatus(reason: "folder_path_missing", message: raw)
        #expect(SyncUserError.forRefusedRescan(rawMessage: raw, vaultCard: gone).title == L10n.tr("Folder Path Missing"))
        #expect(SyncUserError.forRefusedRescan(rawMessage: raw, vaultCard: nil).title == L10n.tr("Folder Path Missing"))
        #expect(SyncUserError.forRefusedRescan(rawMessage: "rescan: database is locked", vaultCard: nil).title == L10n.tr("Rescan Failed"))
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
                do {
                    #expect(SyncBridgeService.addFolder(id: folderID, label: "Vault", path: own.path) == nil)
                    try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: own))
                    SyncBridgeService.noteFolderStorage()
                    try Data("# Note\n".utf8).write(to: own.appendingPathComponent("note.md"))
                    try await scanUntilIndexed()
                } catch {
                    // The manager polls from the moment it adopted the
                    // engine; left running, its poll could start an engine
                    // during the next serialized test.
                    tearDown()
                    throw error
                }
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

            /// A copy of the folder's `.stfolder` in its place — what a copy
            /// of the vault carries along. The copy is made before the
            /// original goes, so it cannot be handed the original's numbers.
            func replaceTheMarkerDirectory() throws {
                let directory = own.appendingPathComponent(".stfolder", isDirectory: true)
                let replacement = own.appendingPathComponent(".stfolder-copy", isDirectory: true)
                try FileManager.default.copyItem(at: directory, to: replacement)
                try FileManager.default.removeItem(at: directory)
                try FileManager.default.moveItem(at: replacement, to: directory)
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
            /// folder cannot be reached — the card under Sync Issues — or,
            /// with `shown` false, no longer lists it.
            func waitUntilItsCard(shown: Bool = true) async -> Bool {
                for _ in 0..<100 {
                    if manager.unreachableFolders.contains(where: { $0.id == folderID }) == shown { return true }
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

            // The manager's own rescan can be the first one after the move;
            // then the engine records the refusal as the folder's error a
            // moment after it answers, and the status re-read finds it.
            await rig.manager.performForegroundSync()
            #expect(rig.manager.userError == nil, "raised: \(rig.manager.userError?.title ?? "") / \(rig.manager.error ?? "")")
            #expect(rig.manager.error == nil)

            // What the app keys on: the engine's answer for a missing folder.
            let answer = SyncBridgeService.rescanFolder(folderID: rig.folderID)
            #expect(answer == "rescan: folder path missing", "the engine answered: \(answer ?? "nothing")")
            #expect(await rig.waitUntilItsCard(), "the vault never got its own card")
            #expect(rig.manager.folderUserError(folderID: rig.folderID)?.title == L10n.tr("Folder Path Missing"))

            // The reported symptom: the error stayed after the reconnect.
            // Once a poll has taken the card away, nothing is left, before
            // any further request.
            try await rig.reconnect()
            #expect(await rig.waitUntilItsCard(shown: false), "the card stayed after the reconnect")
            #expect(rig.manager.userError == nil, "left after the reconnect: \(rig.manager.userError?.title ?? "")")
            #expect(rig.manager.error == nil)
            await rig.manager.performForegroundSync()
            #expect(rig.manager.userError == nil, "raised after the reconnect: \(rig.manager.userError?.title ?? "")")
            #expect(rig.manager.error == nil)
        }

        /// A copy of `.stfolder` in the vault's place, and the engine stops
        /// syncing the folder there (#329, decision 084). Its refused rescan
        /// is the vault's state, as a missing folder's is.
        @MainActor
        @Test("A vault the engine refuses for its directory (#329): the refused rescan stays with the vault")
        func foregroundSyncOverAVaultRefusedForItsDirectory() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            try rig.replaceTheMarkerDirectory()

            await rig.manager.performForegroundSync()
            #expect(rig.manager.userError == nil, "raised: \(rig.manager.userError?.title ?? "") / \(rig.manager.error ?? "")")
            #expect(rig.manager.error == nil)

            let answer = SyncBridgeService.rescanFolder(folderID: rig.folderID)
            #expect(answer?.contains("not the directory this folder synced in") == true, "the engine answered: \(answer ?? "nothing")")
            let reason = await SyncthingManager.folderErrorReason(afterRefusalOf: rig.folderID, attempts: 200)
            #expect(reason == "folder_not_its_directory", "the folder's reason: \(reason ?? "none")")
        }

        /// The engine refuses to scan a paused vault, and the refusal was
        /// raised as "Could Not Start Sync — VaultSync reported an unexpected
        /// error" whenever no other vault was asked. This is the paused case
        /// of #473, fixed here with #374.
        @MainActor
        @Test("A paused vault is not asked to rescan, and raises nothing (#473)")
        func pausedVaultIsNotAsked_issue473() async throws {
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
