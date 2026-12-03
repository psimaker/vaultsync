import Foundation
import os
import Testing
@testable import VaultSync

extension EngineBridgeSuites {
    /// The poll checks that the engine runs, then reads the folder list, the
    /// folders' states and their conflicts. An engine that stops in between
    /// answers an empty list and no conflicts, and the poll applied them:
    /// the saved last sync of every vault was cut to the empty list, and the
    /// baseline for conflict notifications fell to 0, so the next background
    /// run notified about the same conflicts again (#477).
    @MainActor
    @Suite("A folder read from a stopped engine forgets no vault's last sync (#477)")
    struct Issue477StoppedFolderReadTests {

        private static let baselineKey = "conflict-notification-last-count-v1"

        private func waitUntil(seconds: Double = 20, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition() {
                if Date() >= deadline { return false }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return true
        }

        @Test("An engine that stops between the poll's check and its reads leaves the saved last sync and the conflict baseline as they were")
        func engineStoppingBetweenTheChecksAndTheReads() async throws {
            TestSupport.resetSyncthingState()
            let historyDefaults = TestSupport.makeIsolatedDefaults(label: "issue477")
            let store = SyncHistoryStore(defaults: historyDefaults)
            let folderID = "issue477-\(UUID().uuidString)"
            let sandbox = FileManager.default.temporaryDirectory
                .appendingPathComponent("issue477-\(UUID().uuidString)", isDirectory: true)
            let vault = sandbox.appendingPathComponent("Vault", isDirectory: true)
            let savedBaseline = UserDefaults.standard.object(forKey: Self.baselineKey)
            let wasSceneActive = BackgroundSyncService.isSceneActive()
            let manager = SyncthingManager(syncHistoryStore: store)
            defer {
                SyncthingManager._testAfterPollCheck.withLock { $0 = nil }
                manager.stop()
                BackgroundSyncService.setSceneActive(wasSceneActive)
                UserDefaults.standard.set(savedBaseline, forKey: Self.baselineKey)
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: sandbox)
            }

            BackgroundSyncService.setSceneActive(true)
            await manager.start()
            try #require(manager.isRunning)
            #expect(manager.addFolder(id: folderID, label: "Vault", path: vault.path) == nil)
            try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: vault))
            try Data("note".utf8).write(to: vault.appendingPathComponent("Note.md"))
            try Data("other".utf8).write(to: vault.appendingPathComponent("Note.sync-conflict-20261127-120000-ABCDEFG.md"))

            // The vault synced once, and the active scene has seen its conflict.
            let lastSync = Date(timeIntervalSince1970: 1_790_000_000)
            store.save(globalLastSync: lastSync, lastSyncByFolder: [folderID: lastSync])
            manager._testSetLastSyncTimes(global: lastSync, byFolder: [folderID: lastSync])
            try #require(await waitUntil {
                manager.conflictFiles[folderID]?.count == 1
                    && UserDefaults.standard.integer(forKey: Self.baselineKey) == 1
            })
            #expect(store.load().lastSyncByFolder[folderID] == lastSync)

            // Every value the baseline takes from here on: a fall to 0 and
            // back within a second is what makes a background run notify again.
            let baselines = OSAllocatedUnfairLock(initialState: [Int]())
            let observer = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: nil, queue: nil
            ) { _ in
                let value = UserDefaults.standard.integer(forKey: Self.baselineKey)
                baselines.withLock { $0.append(value) }
            }
            defer { NotificationCenter.default.removeObserver(observer) }

            // The engine stops between a poll's check and its reads, as one
            // that exits by itself does; the next poll finds it gone and
            // starts it once more.
            let stops = OSAllocatedUnfairLock(initialState: 0)
            SyncthingManager._testAfterPollCheck.withLock {
                $0 = {
                    let first = stops.withLock { count in
                        count += 1
                        return count == 1
                    }
                    if first { _ = SyncBridgeService.stopSyncthing() }
                }
            }
            try #require(await waitUntil(seconds: 30) { manager._testEngineDeathAutoRestartConsumed() })
            SyncthingManager._testAfterPollCheck.withLock { $0 = nil }

            // Read right after the death was handled: the restart needs a
            // second to start the engine, so it has read nothing yet.
            #expect(UserDefaults.standard.integer(forKey: Self.baselineKey) == 1, "the conflict baseline fell")
            #expect(store.load().lastSyncByFolder[folderID] == lastSync, "the vault's saved last sync was forgotten")
            #expect(manager.lastSyncTimeByFolder[folderID] == lastSync)

            // The restarted engine is read again.
            try #require(await waitUntil { manager.isRunning && manager.conflictFiles[folderID]?.count == 1 })
            let seen = baselines.withLock { $0 }
            #expect(!seen.contains(0), "the conflict baseline fell to 0 on the way: \(seen)")
        }
    }
}
