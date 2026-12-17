import Foundation
import os
import Testing
@testable import VaultSync

extension EngineBridgeSuites {
    /// A sync request rescans a vault that reads "syncing" too: that scan may
    /// have passed an edit already. What the app shows stays as the sync under
    /// way left it: no error cleared or raised, no widget write (#635).
    @Suite("A sync request rescans a vault that is already syncing (#635)")
    struct Issue635SyncingVaultRescanTests {
        @MainActor
        private func waitUntil(seconds: Double = 20, _ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
            while !condition() {
                if ContinuousClock.now >= deadline { return false }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return true
        }

        @MainActor
        @Test("A vault that reads \"syncing\" still gets its rescan, and what the app shows stays (#635)")
        func aSyncingVaultIsRescanned() async throws {
            TestSupport.resetSyncthingState()
            let manager = SyncthingManager()
            await manager.start()
            try #require(manager.isRunning)
            let folderID = "issue635-syncing-\(UUID().uuidString)"
            let folderURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("vaultsync-tests", isDirectory: true)
                .appendingPathComponent(folderID, isDirectory: true)
            try? FileManager.default.removeItem(at: folderURL)
            let requests = OSAllocatedUnfairLock(initialState: [String]())
            SyncthingManager._testRescan.withLock {
                $0 = { id in
                    requests.withLock { $0.append(id) }
                    return nil
                }
            }
            let release = DispatchSemaphore(value: 0)
            defer {
                release.signal()
                SyncthingManager._testAfterPollCheck.withLock { $0 = nil }
                SyncthingManager._testRescan.withLock { $0 = nil }
                manager.stop()
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: folderURL)
            }
            #expect(SyncBridgeService.addFolder(id: folderID, label: "Issue 635", path: folderURL.path) == nil)
            try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: folderURL))
            try #require(await waitUntil {
                manager.folderStatuses[folderID]?.state == "idle" && manager._testLastWrittenWidgetSnapshot() != nil
            })

            // The next poll waits after its check, so the status set below is
            // what the app last read, as after a poll that saw a sync under way.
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
            manager._testSetFolderStatuses([folderID: SyncthingManager.FolderStatusInfo(payload: .init(
                state: "syncing", stateChanged: "2026-12-17T12:00:00Z", completionPct: 50,
                globalBytes: 0, globalFiles: 1, localBytes: 0, localFiles: 1,
                needBytes: 0, needFiles: 1, inProgressBytes: 0,
                errorReason: nil, errorMessage: nil, errorPath: nil, errorChanged: nil
            ))])
            try #require(manager.isAnySyncing)
            manager._testRaise(error: "an earlier error", userError: nil)
            let widgetBefore = manager._testLastWrittenWidgetSnapshot()
            let ownRequests = { requests.withLock { $0.filter { $0 == folderID }.count } }

            // Pull to refresh.
            await manager.performForegroundSync()
            #expect(ownRequests() == 1, "pull to refresh asks for no rescan")
            #expect(manager.error == "an earlier error", "the request changed the error: \(manager.error ?? "none")")
            #expect(manager._testLastWrittenWidgetSnapshot() == widgetBefore, "the request wrote the widget")

            // The widget and the Shortcut name the vault; a return to the foreground names none.
            manager.triggerForegroundSync(folderID: folderID)
            #expect(await waitUntil { ownRequests() == 2 }, "a request that names the vault asks for no rescan")
            manager.triggerForegroundSync()
            #expect(await waitUntil { ownRequests() == 3 }, "a request for every vault asks for no rescan")
            try await Task.sleep(for: .milliseconds(300))
            #expect(ownRequests() == 3)
            #expect(manager.error == "an earlier error")
            #expect(manager.userError == nil)
            #expect(manager._testLastWrittenWidgetSnapshot() == widgetBefore)
            #expect(manager.folderStatuses[folderID]?.state == "syncing")
        }
    }
}
