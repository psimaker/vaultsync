import Foundation
import os
import Testing
@testable import VaultSync

/// Since #341 the share of a removed vault is pending again the moment its
/// removal lands, while a device that shares it is connected: the engine
/// writes the offer from that device's last cluster config (decision 088,
/// shown against a real peer in `TestIssue341_…` of the bridge suite). What
/// the app does with that offer is shown here: it is listed when the removal
/// returns, and only an explicit accept takes it — the automatic pass never
/// does, in this session or a later one (doctrine 002, decision 006). The
/// bridge's removal and its list are replaced; the record lives in defaults
/// of the test's own. An engine runs all the same: since #464 the manager
/// takes a read of the offered shares as the list only when one running
/// engine answered it, so these tests start one and add nothing to it.
extension EngineBridgeSuites {
    @MainActor
    @Suite("A removed vault's share that is back at once waits for a tap (#341)")
    struct Issue341RemovedShareTests {

        @MainActor
        private final class Rig {
            let suiteName = "issue341-\(UUID().uuidString)"
            let defaults: UserDefaults
            let folderID = "issue341-\(UUID().uuidString)"
            let manager = SyncthingManager()
            /// What the engine lists as pending; empty until the removal lands.
            var pendingJSON = "[]"

            init() {
                defaults = UserDefaults(suiteName: suiteName)!
                manager._testUseRemoval(bridge: { [unowned self] _ in
                    // The removal lands, and inside its commit the engine makes
                    // the share pending again from the peer's announcement.
                    self.pendingJSON = self.offerJSON
                    return nil
                }, defaults: defaults)
                manager._testUsePendingRead { [unowned self] in self.pendingJSON }
            }

            var offerJSON: String {
                "[{\"id\":\"\(folderID)\",\"label\":\"Vault\",\"offeredBy\":[{\"deviceID\":\"PEER\",\"name\":\"Hub\",\"time\":\"2026-11-27T12:00:00Z\"}]}]"
            }

            /// The shares the automatic pass accepts while `manager` holds them.
            func automaticallyAccepted(by manager: SyncthingManager) -> [String] {
                var accepted: [String] = []
                let coordinator = ShareAcceptCoordinator(environment: ShareAcceptCoordinator.Environment(
                    settled: { true },
                    vaultAccessible: { true },
                    pendingFolders: { manager.pendingFolders },
                    autoAcceptEligible: { manager.autoAcceptEligiblePendingFolders },
                    accept: { folder, _ in
                        accepted.append(folder.id)
                        return .accepted
                    },
                    acceptIntoTarget: { _, _ in nil },
                    ignorePendingFolder: { _ in }
                ))
                coordinator.runAutomaticPass()
                return accepted
            }

            func tearDown() {
                FolderPathReconciler.removeRel(forFolder: folderID)
                ManualShareTargetStore.forgetConsent(forFolder: folderID)
                defaults.removePersistentDomain(forName: suiteName)
            }
        }

        /// A running engine, so that a read of the offered shares counts as
        /// the list (#464). Nothing is configured in it.
        private static func startEngine() {
            TestSupport.resetSyncthingState()
            BackgroundSyncService.lifecycleLock.withLock { $0.releaseForeground() }
            #expect(SyncBridgeService.startSyncthing(configDir: TestSupport.syncthingConfigPath()) == nil)
        }

        @Test("The offer is listed when the removal returns, and the automatic pass leaves it")
        func listedAtOnceAndLeftAlone() {
            Self.startEngine()
            defer { TestSupport.resetSyncthingState() }
            let rig = Rig()
            defer { rig.tearDown() }

            #expect(rig.manager.removeFolder(id: rig.folderID) == nil)
            // Listed without waiting for a poll: the manager read the pending
            // shares again once the removal had returned.
            #expect(rig.manager.pendingFolders.map(\.id) == [rig.folderID])
            #expect(rig.manager.actionablePendingFolders.map(\.id) == [rig.folderID])
            #expect(rig.manager.autoAcceptEligiblePendingFolders.isEmpty)
            #expect(rig.automaticallyAccepted(by: rig.manager).isEmpty)
        }

        @Test("A poll that read the offers before the removal does not take the offer that is back away")
        func anOlderPollKeepsTheOffer() {
            Self.startEngine()
            defer { TestSupport.resetSyncthingState() }
            let rig = Rig()
            defer { rig.tearDown() }

            // A poll begins and reads the offers while the vault is still
            // configured: none.
            let pollBegan = rig.manager._testPendingFolderRefreshes()
            #expect(rig.manager.removeFolder(id: rig.folderID) == nil)
            #expect(rig.manager.pendingFolders.map(\.id) == [rig.folderID])
            // That poll applies what it read before the removal: the offer
            // the removal's refresh listed stays.
            rig.manager._testApplyPolledPendingRead(.list([]), refreshesBeforeRead: pollBegan)
            #expect(rig.manager.pendingFolders.map(\.id) == [rig.folderID])
            // A poll that began after the refresh is applied as before.
            rig.manager._testApplyPolledPendingRead(.list([]))
            #expect(rig.manager.pendingFolders.isEmpty)
        }

        @Test("Only a list the manager read itself sets aside a poll's older read of the offers")
        func onlyAListSetsAnOlderPollAside() {
            Self.startEngine()
            defer { TestSupport.resetSyncthingState() }
            let rig = Rig()
            defer { rig.tearDown() }
            let offer = SyncthingManager.PendingFolderInfo(
                id: rig.folderID,
                label: "Vault",
                offeredBy: [SyncthingManager.PendingDeviceInfo(deviceID: "PEER", name: "Hub", time: "2026-11-27T12:00:00Z")]
            )

            // A poll begins. Meanwhile the manager reads the offers itself,
            // and the engine cannot read them: nothing newer was read, so
            // the poll's list is applied.
            let pollBegan = rig.manager._testPendingFolderRefreshes()
            rig.pendingJSON = "error: the offers could not be read"
            let generation = SyncBridgeService.eventStreamGeneration()
            #expect(generation != 0)
            #expect(SyncthingManager.pendingFolderRead(generationBefore: generation, json: rig.pendingJSON, generationAfter: generation) == .unreadable)
            rig.manager._testRefreshPendingFolders()
            #expect(rig.manager._testPendingFolderRefreshes() == pollBegan)
            rig.manager._testApplyPolledPendingRead(.list([offer]), refreshesBeforeRead: pollBegan)
            #expect(rig.manager.pendingFolders.map(\.id) == [rig.folderID])

            // A list read by the manager itself sets an older poll aside.
            rig.pendingJSON = "[]"
            rig.manager._testRefreshPendingFolders()
            #expect(rig.manager._testPendingFolderRefreshes() == pollBegan + 1)
            rig.manager._testApplyPolledPendingRead(.list([offer]), refreshesBeforeRead: pollBegan)
            #expect(rig.manager.pendingFolders.isEmpty)

            // No one engine answered the manager's read: the count stays.
            _ = SyncBridgeService.stopSyncthing()
            rig.pendingJSON = rig.offerJSON
            rig.manager._testRefreshPendingFolders()
            #expect(rig.manager._testPendingFolderRefreshes() == pollBegan + 1)
        }

        @Test("A poll that read the vaults before the removal does not show the removed vault again")
        func aPollFromBeforeTheRemovalLeavesTheVaultRemoved() async throws {
            Self.startEngine()
            defer { TestSupport.resetSyncthingState() }
            let rig = Rig()
            defer { rig.tearDown() }
            let listed = "[{\"id\":\"\(rig.folderID)\",\"label\":\"Vault\",\"path\":\"/issue341/Obsidian/Vault\",\"type\":\"sendreceive\",\"paused\":false,\"deviceIDs\":[]}]"
            // What the engine lists; the removal's own read finds it gone.
            let configured = OSAllocatedUnfairLock(initialState: listed)
            rig.manager._testUseFolderRead { configured.withLock { $0 } }
            rig.manager._testApplyPolledFolderRead(json: listed, readStartedAt: 0, engineRunningAcrossRead: true)
            #expect(rig.manager.folders.map(\.id) == [rig.folderID])

            // The poll's folder read stops until the vault is removed, and
            // then answers the list read before.
            let reached = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            SyncthingManager._testPollReads.withLock {
                $0 = SyncthingManager.PollReads(
                    acceptInFlight: { _ in false },
                    foldersJSON: {
                        reached.signal()
                        release.wait()
                        return listed
                    }
                )
            }
            defer { SyncthingManager._testPollReads.withLock { $0 = nil } }

            let poll = Task { await rig.manager._testPollOnce() }
            let pollRead = await withCheckedContinuation { (read: CheckedContinuation<Bool, Never>) in
                DispatchQueue.global().async {
                    read.resume(returning: reached.wait(timeout: .now() + 30) == .success)
                }
            }
            guard pollRead else {
                Issue.record("the poll did not read the folder list within 30 seconds")
                release.signal()
                await poll.value
                return
            }
            configured.withLock { $0 = "[]" }
            #expect(rig.manager.removeFolder(id: rig.folderID) == nil)
            #expect(rig.manager.folders.isEmpty)
            release.signal()
            await poll.value

            #expect(!rig.manager.folders.contains { $0.id == rig.folderID }, "the vault removed during the poll is not listed again")
            #expect(rig.manager.pendingFolders.map(\.id) == [rig.folderID], "its share waits for a tap")
        }

        @Test("A later start finds the offer waiting for a tap too")
        func laterStartLeavesItAlone() {
            Self.startEngine()
            defer { TestSupport.resetSyncthingState() }
            let rig = Rig()
            defer { rig.tearDown() }

            #expect(rig.manager.removeFolder(id: rig.folderID) == nil)
            // The app is ended and opened again: the record is read from the
            // defaults, and the engine lists the offer as before.
            let later = SyncthingManager()
            later._testUseRemoval(bridge: { _ in nil }, defaults: rig.defaults)
            later._testSetPendingFolders(rig.manager.pendingFolders)
            #expect(later.pendingFolders.map(\.id) == [rig.folderID])
            #expect(later.userRemovedFolderIDs.contains(rig.folderID))
            #expect(later.autoAcceptEligiblePendingFolders.isEmpty)
            #expect(rig.automaticallyAccepted(by: later).isEmpty)
            // The note that a pending share was seen is kept where the
            // record is, in the test's own defaults, and read from there.
            #expect(later.hasSeenPendingFolderOffer)
            let freshSuite = "issue341-fresh-\(UUID().uuidString)"
            let fresh = UserDefaults(suiteName: freshSuite)!
            defer { fresh.removePersistentDomain(forName: freshSuite) }
            let another = SyncthingManager()
            another._testUseRemoval(bridge: { _ in nil }, defaults: fresh)
            #expect(!another.hasSeenPendingFolderOffer)
        }
    }
}
