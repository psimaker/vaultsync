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
            let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
            while !condition() {
                if ContinuousClock.now >= deadline { return false }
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

            // The manager's clock stands still, so the device below stays
            // within the engine's first minute however long the setup takes.
            let frozen = Date()
            manager.now = { frozen }
            BackgroundSyncService.setSceneActive(true)
            await manager.start()
            try #require(manager.isRunning)
            #expect(manager.addFolder(id: folderID, label: "Vault", path: vault.path) == nil)
            try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: vault))
            try Data("note".utf8).write(to: vault.appendingPathComponent("Note.md"))
            try Data("other".utf8).write(to: vault.appendingPathComponent("Note.sync-conflict-20261127-120000-ABCDEFG.md"))
            // A device the vault syncs with; it never connects, and within
            // the engine's first minute it counts as connecting.
            let peer = TestSupport.samplePeerDeviceID
            #expect(manager.addDevice(id: peer, name: "Peer") == nil)
            #expect(manager.shareFolderWithDevice(folderID: folderID, deviceID: peer) == nil)

            // The vault synced once, and the active scene has seen its conflict.
            let lastSync = Date(timeIntervalSince1970: 1_790_000_000)
            store.save(globalLastSync: lastSync, lastSyncByFolder: [folderID: lastSync])
            manager._testSetLastSyncTimes(global: lastSync, byFolder: [folderID: lastSync])
            try #require(await waitUntil {
                manager.conflictFiles[folderID]?.count == 1
                    && UserDefaults.standard.integer(forKey: Self.baselineKey) == 1
                    && manager.devices.contains { $0.deviceID == peer }
                    // A poll that read the folders before the share can
                    // apply its older list after it (#451): wait for one
                    // that lists the device.
                    && manager.folders.first { $0.id == folderID }?.deviceIDs.contains(peer) == true
            })
            #expect(store.load().lastSyncByFolder[folderID] == lastSync)
            try #require(manager.disconnectedRequiredDeviceIDs.isEmpty)

            // Whether the vault's device ever reads as gone from the
            // configuration before the death handling resets the manager: the
            // device list a stopped engine answers is empty, while the vault
            // is kept. After the reset, the start's own reconcile lists the
            // vault before the next poll lists its device; that order is the
            // start's, not this read's, and is not counted here. The reset
            // moves the attachment on, which a sample cannot miss the way it
            // can miss the moment the lists are empty.
            var deviceReadAsGone = false
            let attachmentAtStop = manager._testEngineAttachment()
            var trace: [String] = []
            func sample() {
                let attachment = manager._testEngineAttachment()
                if attachment == attachmentAtStop, !manager.disconnectedRequiredDeviceIDs.isEmpty { deviceReadAsGone = true }
                let line = "attachment=\(attachment - attachmentAtStop) vaults=\(manager.folders.count) devices=\(manager.devices.count) gone=\(manager.disconnectedRequiredDeviceIDs.count)"
                if trace.last != line { trace.append(line) }
            }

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
            try #require(await waitUntil(seconds: 30) {
                sample()
                return manager._testEngineDeathAutoRestartConsumed()
            })
            SyncthingManager._testAfterPollCheck.withLock { $0 = nil }

            // Read right after the death was handled: the restart needs a
            // second to start the engine, so it has read nothing yet.
            #expect(UserDefaults.standard.integer(forKey: Self.baselineKey) == 1, "the conflict baseline fell")
            #expect(store.load().lastSyncByFolder[folderID] == lastSync, "the vault's saved last sync was forgotten")
            #expect(manager.lastSyncTimeByFolder[folderID] == lastSync)

            // The restarted engine is read again, and its reads apply: the
            // vault, its device, its state and its conflict are back.
            try #require(await waitUntil {
                sample()
                return manager.isRunning
                    && manager.folders.contains { $0.id == folderID }
                    && manager.devices.contains { $0.deviceID == peer }
                    && manager.folderStatuses[folderID] != nil
                    && manager.conflictFiles[folderID]?.count == 1
            })
            let seen = baselines.withLock { $0 }
            #expect(!seen.contains(0), "the conflict baseline fell to 0 on the way: \(seen)")
            #expect(store.load().lastSyncByFolder[folderID] == lastSync)
            #expect(!deviceReadAsGone, "the vault's device read as gone from the configuration before the reset: \(trace)")
        }

        @Test("A poll read that began before a reset applies nothing, and the next read after the engine is attached again applies")
        func pollReadFromBeforeAResetAppliesNothing() async throws {
            TestSupport.resetSyncthingState()
            let folderID = "issue477-reset-\(UUID().uuidString)"
            let sandbox = FileManager.default.temporaryDirectory
                .appendingPathComponent("issue477-reset-\(UUID().uuidString)", isDirectory: true)
            let vault = sandbox.appendingPathComponent("Vault", isDirectory: true)
            let savedBaseline = UserDefaults.standard.object(forKey: Self.baselineKey)
            let manager = SyncthingManager(
                syncHistoryStore: SyncHistoryStore(defaults: TestSupport.makeIsolatedDefaults(label: "issue477-reset"))
            )
            let release = DispatchSemaphore(value: 0)
            defer {
                SyncthingManager._testAfterPollCheck.withLock { $0 = nil }
                release.signal()
                manager.stop()
                UserDefaults.standard.set(savedBaseline, forKey: Self.baselineKey)
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: sandbox)
            }

            await manager.start()
            try #require(manager.isRunning)
            #expect(manager.addFolder(id: folderID, label: "Vault", path: vault.path) == nil)
            try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: vault))
            try Data("note".utf8).write(to: vault.appendingPathComponent("Note.md"))
            try Data("other".utf8).write(to: vault.appendingPathComponent("Note.sync-conflict-20261127-120000-ABCDEFG.md"))
            try #require(await waitUntil {
                manager.folderStatuses[folderID] != nil && manager.conflictFiles[folderID]?.count == 1
            })

            // The next poll stops after its check and waits; the manager is
            // reset meanwhile, as when the app comes back over an engine a
            // background task handled. The engine itself keeps running, so
            // every read the poll then makes is a real answer — of the
            // engine as it was before the reset.
            let armed = OSAllocatedUnfairLock(initialState: true)
            let reached = OSAllocatedUnfairLock(initialState: false)
            SyncthingManager._testAfterPollCheck.withLock {
                $0 = {
                    let first = armed.withLock { isArmed in
                        defer { isArmed = false }
                        return isArmed
                    }
                    guard first else { return }
                    reached.withLock { $0 = true }
                    _ = release.wait(timeout: .now() + 30)
                }
            }
            try #require(await waitUntil { reached.withLock { $0 } })
            manager.resetForRestart()
            release.signal()

            // The poll goes on and reads; nothing it read shows. Without the
            // rule its reads land within milliseconds.
            let applied = await waitUntil(seconds: 3) {
                !manager.folders.isEmpty || !manager.folderStatuses.isEmpty || !manager.conflictFiles.isEmpty
            }
            #expect(!applied, "a read from before the reset was applied: \(manager.folders.map(\.id))")
            SyncthingManager._testAfterPollCheck.withLock { $0 = nil }

            // Attached again, the next poll reads the engine and applies.
            #expect(manager.adoptRunningEngine())
            try #require(await waitUntil {
                manager.folders.contains { $0.id == folderID }
                    && manager.folderStatuses[folderID] != nil
                    && manager.conflictFiles[folderID]?.count == 1
            })
        }

        @Test("A conflict read with no engine running changes neither the conflicts shown nor the baseline")
        func conflictReadWithoutAnEngine() async throws {
            TestSupport.resetSyncthingState()
            try #require(!SyncBridgeService.isRunning())
            let folderID = "issue477-conflicts-\(UUID().uuidString)"
            let savedBaseline = UserDefaults.standard.object(forKey: Self.baselineKey)
            let wasSceneActive = BackgroundSyncService.isSceneActive()
            defer {
                BackgroundSyncService.setSceneActive(wasSceneActive)
                UserDefaults.standard.set(savedBaseline, forKey: Self.baselineKey)
            }
            let manager = SyncthingManager(
                syncHistoryStore: SyncHistoryStore(defaults: TestSupport.makeIsolatedDefaults(label: "issue477-conflicts"))
            )
            let folders = try JSONDecoder().decode(
                [SyncthingManager.FolderInfo].self,
                from: Data(#"[{"id":"\#(folderID)","label":"Vault","path":"/tmp/issue477/vault","type":"sendreceive","paused":false,"deviceIDs":[]}]"#.utf8)
            )
            manager._testSetFolders(folders)
            manager._testSetConflictFiles([folderID: [
                SyncthingManager.ConflictInfo(
                    originalPath: "Note.md",
                    conflictPath: "Note.sync-conflict-20261127-120000-ABCDEFG.md",
                    conflictDate: "2026-11-27T12:00:00Z",
                    deviceShortID: "ABCDEFG"
                )
            ]])
            BackgroundSyncService.setSceneActive(true)
            UserDefaults.standard.set(1, forKey: Self.baselineKey)

            // The clean-up reads the conflicts again after every outcome; with
            // no engine running, the bridge answers each folder with none.
            let outcome = await manager.skipFileAndCleanupConflicts(folderID: folderID, originalPath: "Note.md")

            #expect(outcome.error != nil)
            #expect(manager.conflictFiles[folderID]?.count == 1)
            #expect(UserDefaults.standard.integer(forKey: Self.baselineKey) == 1)
        }

        /// Starts `manager` with one vault in `vault` holding a note and one
        /// conflict copy, and waits until a poll has read the vault's state
        /// and its conflict.
        private func startWithAVaultAndAConflict(
            _ manager: SyncthingManager,
            folderID: String,
            vault: URL
        ) async throws {
            await manager.start()
            try #require(manager.isRunning)
            #expect(manager.addFolder(id: folderID, label: "Vault", path: vault.path) == nil)
            try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: vault))
            try Data("note".utf8).write(to: vault.appendingPathComponent("Note.md"))
            try Data("other".utf8).write(to: vault.appendingPathComponent("Note.sync-conflict-20261127-120000-ABCDEFG.md"))
            try #require(await waitUntil {
                manager.folderStatuses[folderID] != nil && manager.conflictFiles[folderID]?.count == 1
            })
        }

        @Test("A sync request over an engine that stopped before the poll noticed ends quietly: no rescan, no error, no widget write")
        func syncRequestOverAnEngineThatStoppedUnnoticed() async throws {
            TestSupport.resetSyncthingState()
            let folderID = "issue477-request-\(UUID().uuidString)"
            let sandbox = FileManager.default.temporaryDirectory
                .appendingPathComponent("issue477-request-\(UUID().uuidString)", isDirectory: true)
            let vault = sandbox.appendingPathComponent("Vault", isDirectory: true)
            let savedBaseline = UserDefaults.standard.object(forKey: Self.baselineKey)
            let manager = SyncthingManager(
                syncHistoryStore: SyncHistoryStore(defaults: TestSupport.makeIsolatedDefaults(label: "issue477-request"))
            )
            let release = DispatchSemaphore(value: 0)
            defer {
                SyncthingManager._testAfterPollCheck.withLock { $0 = nil }
                release.signal()
                manager.stop()
                UserDefaults.standard.set(savedBaseline, forKey: Self.baselineKey)
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: sandbox)
            }

            try await startWithAVaultAndAConflict(manager, folderID: folderID, vault: vault)
            try #require(await waitUntil {
                manager.folderStatuses[folderID]?.state == "idle" && manager._testLastWrittenWidgetSnapshot() != nil
            })

            // The next poll waits after its check, so nothing notices the
            // stop below: the manager stays attached and keeps its vaults,
            // as in the moment between an engine's exit and the poll that
            // finds it gone.
            let armed = OSAllocatedUnfairLock(initialState: true)
            let reached = OSAllocatedUnfairLock(initialState: false)
            SyncthingManager._testAfterPollCheck.withLock {
                $0 = {
                    let first = armed.withLock { isArmed in
                        defer { isArmed = false }
                        return isArmed
                    }
                    guard first else { return }
                    reached.withLock { $0 = true }
                    _ = release.wait(timeout: .now() + 30)
                }
            }
            try #require(await waitUntil { reached.withLock { $0 } })
            _ = SyncBridgeService.stopSyncthing()
            try #require(!SyncBridgeService.isRunning())
            try #require(manager.isRunning && manager.folders.contains { $0.id == folderID })
            let widgetBefore = manager._testLastWrittenWidgetSnapshot()

            // A request for every vault, and one that names the vault: as when
            // the list was emptied by the stopped engine's answer, both end
            // before any rescan.
            await manager.performForegroundSync()
            await manager.performForegroundSync(folderID: folderID)

            #expect(manager.error == nil, "the request raised \(manager.error ?? "")")
            #expect(manager.userError == nil)
            #expect(manager._testLastWrittenWidgetSnapshot() == widgetBefore, "the request wrote the widget")

            // Released, the poll goes on and finds the engine gone; the
            // restart reads the vault again.
            release.signal()
            SyncthingManager._testAfterPollCheck.withLock { $0 = nil }
            try #require(await waitUntil(seconds: 30) {
                manager._testEngineDeathAutoRestartConsumed()
                    && manager.isRunning
                    && manager.folders.contains { $0.id == folderID }
            })
        }

        /// Records every value the conflict baseline takes until removed.
        private final class BaselineRecorder: @unchecked Sendable {
            private let values = OSAllocatedUnfairLock(initialState: [Int]())
            private var observer: NSObjectProtocol?

            init() {
                observer = NotificationCenter.default.addObserver(
                    forName: UserDefaults.didChangeNotification, object: nil, queue: nil
                ) { [values] _ in
                    let value = UserDefaults.standard.integer(forKey: Issue477StoppedFolderReadTests.baselineKey)
                    values.withLock { $0.append(value) }
                }
            }

            var seen: [Int] { values.withLock { $0 } }

            func remove() {
                if let observer { NotificationCenter.default.removeObserver(observer) }
                observer = nil
            }
        }

        @Test("An engine that stops inside the poll's read of the vaults' states and conflicts leaves the conflict baseline as it was")
        func engineStoppingInsideTheStatusRead() async throws {
            TestSupport.resetSyncthingState()
            let folderID = "issue477-status-\(UUID().uuidString)"
            let sandbox = FileManager.default.temporaryDirectory
                .appendingPathComponent("issue477-status-\(UUID().uuidString)", isDirectory: true)
            let vault = sandbox.appendingPathComponent("Vault", isDirectory: true)
            let savedBaseline = UserDefaults.standard.object(forKey: Self.baselineKey)
            let wasSceneActive = BackgroundSyncService.isSceneActive()
            let manager = SyncthingManager(
                syncHistoryStore: SyncHistoryStore(defaults: TestSupport.makeIsolatedDefaults(label: "issue477-status"))
            )
            defer {
                SyncthingManager._testInPollStatusRead.withLock { $0 = nil }
                manager.stop()
                BackgroundSyncService.setSceneActive(wasSceneActive)
                UserDefaults.standard.set(savedBaseline, forKey: Self.baselineKey)
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: sandbox)
            }

            BackgroundSyncService.setSceneActive(true)
            try await startWithAVaultAndAConflict(manager, folderID: folderID, vault: vault)
            try #require(await waitUntil { UserDefaults.standard.integer(forKey: Self.baselineKey) == 1 })
            let baselines = BaselineRecorder()
            defer { baselines.remove() }

            // The engine stops after the read's generation check and before
            // its reads, which then answer no state and no conflicts; the
            // next poll finds the engine gone and starts it once more.
            let stops = OSAllocatedUnfairLock(initialState: 0)
            SyncthingManager._testInPollStatusRead.withLock {
                $0 = {
                    let first = stops.withLock { count in
                        count += 1
                        return count == 1
                    }
                    if first { _ = SyncBridgeService.stopSyncthing() }
                }
            }
            try #require(await waitUntil(seconds: 30) { manager._testEngineDeathAutoRestartConsumed() })
            SyncthingManager._testInPollStatusRead.withLock { $0 = nil }

            try #require(await waitUntil {
                manager.isRunning
                    && manager.folderStatuses[folderID] != nil
                    && manager.conflictFiles[folderID]?.count == 1
            })
            #expect(!baselines.seen.contains(0), "the conflict baseline fell to 0 on the way: \(baselines.seen)")
        }

        @Test("A reset of the manager while the poll reads the vaults' states and conflicts: nothing of that read applies, and the next read after the engine is attached again does")
        func resetInsideTheStatusRead() async throws {
            TestSupport.resetSyncthingState()
            let folderID = "issue477-status-reset-\(UUID().uuidString)"
            let sandbox = FileManager.default.temporaryDirectory
                .appendingPathComponent("issue477-status-reset-\(UUID().uuidString)", isDirectory: true)
            let vault = sandbox.appendingPathComponent("Vault", isDirectory: true)
            let savedBaseline = UserDefaults.standard.object(forKey: Self.baselineKey)
            let manager = SyncthingManager(
                syncHistoryStore: SyncHistoryStore(defaults: TestSupport.makeIsolatedDefaults(label: "issue477-status-reset"))
            )
            let release = DispatchSemaphore(value: 0)
            defer {
                SyncthingManager._testInPollStatusRead.withLock { $0 = nil }
                release.signal()
                manager.stop()
                UserDefaults.standard.set(savedBaseline, forKey: Self.baselineKey)
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: sandbox)
            }

            try await startWithAVaultAndAConflict(manager, folderID: folderID, vault: vault)

            // The next read of the states waits after its generation check;
            // the manager is reset meanwhile while the engine keeps running,
            // so every read it then makes is a real answer of the engine as
            // it was before the reset.
            let armed = OSAllocatedUnfairLock(initialState: true)
            let reached = OSAllocatedUnfairLock(initialState: false)
            SyncthingManager._testInPollStatusRead.withLock {
                $0 = {
                    let first = armed.withLock { isArmed in
                        defer { isArmed = false }
                        return isArmed
                    }
                    guard first else { return }
                    reached.withLock { $0 = true }
                    _ = release.wait(timeout: .now() + 30)
                }
            }
            try #require(await waitUntil { reached.withLock { $0 } })
            manager.resetForRestart()
            release.signal()

            let applied = await waitUntil(seconds: 3) {
                !manager.folderStatuses.isEmpty || !manager.conflictFiles.isEmpty
            }
            #expect(!applied, "a read of the states from before the reset was applied")
            SyncthingManager._testInPollStatusRead.withLock { $0 = nil }

            #expect(manager.adoptRunningEngine())
            try #require(await waitUntil {
                manager.folders.contains { $0.id == folderID }
                    && manager.folderStatuses[folderID] != nil
                    && manager.conflictFiles[folderID]?.count == 1
            })
        }

        @Test("An engine that stops inside a conflict read after a clean-up changes neither the conflicts shown nor the baseline")
        func engineStoppingInsideAConflictRead() async throws {
            TestSupport.resetSyncthingState()
            let folderID = "issue477-conflict-read-\(UUID().uuidString)"
            let sandbox = FileManager.default.temporaryDirectory
                .appendingPathComponent("issue477-conflict-read-\(UUID().uuidString)", isDirectory: true)
            let vault = sandbox.appendingPathComponent("Vault", isDirectory: true)
            let savedBaseline = UserDefaults.standard.object(forKey: Self.baselineKey)
            let wasSceneActive = BackgroundSyncService.isSceneActive()
            let manager = SyncthingManager(
                syncHistoryStore: SyncHistoryStore(defaults: TestSupport.makeIsolatedDefaults(label: "issue477-conflict-read"))
            )
            defer {
                SyncthingManager._testInConflictRead.withLock { $0 = nil }
                manager.stop()
                BackgroundSyncService.setSceneActive(wasSceneActive)
                UserDefaults.standard.set(savedBaseline, forKey: Self.baselineKey)
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: sandbox)
            }

            BackgroundSyncService.setSceneActive(true)
            try await startWithAVaultAndAConflict(manager, folderID: folderID, vault: vault)
            try #require(await waitUntil { UserDefaults.standard.integer(forKey: Self.baselineKey) == 1 })
            let baselines = BaselineRecorder()
            defer { baselines.remove() }

            // A clean-up for another note: it removes no copy, so the
            // vault's one conflict stays on disk. The engine stops inside
            // the conflict read that follows, after its generation check.
            let stops = OSAllocatedUnfairLock(initialState: 0)
            SyncthingManager._testInConflictRead.withLock {
                $0 = {
                    let first = stops.withLock { count in
                        count += 1
                        return count == 1
                    }
                    if first { _ = SyncBridgeService.stopSyncthing() }
                }
            }
            _ = await manager.skipFileAndCleanupConflicts(folderID: folderID, originalPath: "Other.md")
            SyncthingManager._testInConflictRead.withLock { $0 = nil }
            #expect(stops.withLock { $0 } == 1, "the conflict read did not run")
            #expect(UserDefaults.standard.integer(forKey: Self.baselineKey) == 1, "the conflict baseline fell")

            // The poll finds the engine gone and starts it once more; its
            // read shows the conflict that never went away.
            try #require(await waitUntil(seconds: 30) {
                manager._testEngineDeathAutoRestartConsumed()
                    && manager.isRunning
                    && manager.conflictFiles[folderID]?.count == 1
            })
            #expect(!baselines.seen.contains(0), "the conflict baseline fell to 0 on the way: \(baselines.seen)")
        }
    }
}

/// The rule of the folder apply on its own (#477): a list counts only when
/// one engine answered the whole read, and each read is judged by itself,
/// so a skipped read never holds the list once one engine answers again.
@Suite("A folder list no one engine answered keeps the vaults shown (#477)")
struct Issue477FolderReadRuleTests {
    private static func listJSON(_ ids: [String]) -> String {
        let items = ids.map {
            #"{"id":"\#($0)","label":"\#($0)","path":"/tmp/issue477/\#($0)","type":"sendreceive","paused":false,"deviceIDs":[]}"#
        }
        return "[\(items.joined(separator: ","))]"
    }

    @MainActor
    @Test("A read across no one engine keeps the list; the next read one engine answered applies, an empty one too")
    func readsAreJudgedOneByOne() {
        let defaults = TestSupport.makeIsolatedDefaults(label: "Issue477Rule")
        let manager = SyncthingManager(syncHistoryStore: SyncHistoryStore(defaults: defaults, storageKey: "history"))
        manager._testSetRunning(true)
        func apply(_ ids: [String], oneEngine: Bool) -> [String] {
            manager._testApplyPolledFolderRead(json: Self.listJSON(ids), readStartedAt: 0, engineRunningAcrossRead: oneEngine)
            return manager.folders.map(\.id)
        }

        #expect(apply(["vault-a"], oneEngine: true) == ["vault-a"])
        // A stopped engine's empty answer, and a list read across a restart.
        #expect(apply([], oneEngine: false) == ["vault-a"])
        #expect(apply(["vault-b"], oneEngine: false) == ["vault-a"])
        // One engine answered: its list applies, an empty one as well.
        #expect(apply(["vault-b"], oneEngine: true) == ["vault-b"])
        #expect(apply([], oneEngine: true) == [])
    }
}
