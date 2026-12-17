import Foundation
import os
import Testing
@testable import VaultSync

extension EngineBridgeSuites {
    /// A sync request rescans each vault on its own (#635): during a sync it
    /// asks and returns, leaving what the app shows to that sync; with none
    /// under way it waits, and a refusal raises the error as before.
    @Suite("Sync requests rescan each vault on its own (#635)")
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
        private static func startWithAFolder(_ manager: SyncthingManager, _ folderID: String) async throws -> URL {
            TestSupport.resetSyncthingState()
            await manager.start()
            try #require(manager.isRunning)
            let folderURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("vaultsync-tests", isDirectory: true)
                .appendingPathComponent(folderID, isDirectory: true)
            try? FileManager.default.removeItem(at: folderURL)
            #expect(SyncBridgeService.addFolder(id: folderID, label: "Issue 635", path: folderURL.path) == nil)
            try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: folderURL))
            return folderURL
        }

        @MainActor
        @Test("A request during a sync returns at once, and a vault that reads \"syncing\" still gets its rescan (#635)")
        func aSyncingVaultIsRescanned() async throws {
            let folderID = "issue635-syncing-\(UUID().uuidString)"
            let requests = OSAllocatedUnfairLock(initialState: 0)
            let gate = DispatchSemaphore(value: 0)
            let manager = SyncthingManager(folderRescans: FolderRescans(environment: .init(rescan: { id in
                guard id == folderID else { return nil }
                // The first rescan blocks, as one behind a long pull does.
                if requests.withLock({ $0 += 1; return $0 }) == 1 { _ = gate.wait(timeout: .now() + 30) }
                return nil
            })))
            let release = DispatchSemaphore(value: 0)
            let folderURL = try await Self.startWithAFolder(manager, folderID)
            defer {
                gate.signal()
                release.signal()
                SyncthingManager._testAfterPollCheck.withLock { $0 = nil }
                manager.stop()
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: folderURL)
            }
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
            let asked = { requests.withLock { $0 } }

            // Pull to refresh returns while its rescan still blocks.
            let started = ContinuousClock.now
            await manager.performForegroundSync()
            #expect(ContinuousClock.now - started < .seconds(5), "pull to refresh waited for the rescan")
            #expect(await waitUntil { asked() == 1 }, "pull to refresh asks for no rescan")
            #expect(manager.error == "an earlier error", "the request changed the error: \(manager.error ?? "none")")
            #expect(manager._testLastWrittenWidgetSnapshot() == widgetBefore, "the request wrote the widget")
            gate.signal()

            // The widget and the Shortcut name the vault; a return to the foreground names none.
            manager.triggerForegroundSync(folderID: folderID)
            #expect(await waitUntil { asked() == 2 }, "a request that names the vault asks for no rescan")
            manager.triggerForegroundSync()
            #expect(await waitUntil { asked() == 3 }, "a request for every vault asks for no rescan")
            try await Task.sleep(for: .milliseconds(300))
            #expect(asked() == 3)
            #expect(manager.error == "an earlier error")
            #expect(manager.userError == nil)
            #expect(manager._testLastWrittenWidgetSnapshot() == widgetBefore)
            #expect(manager.folderStatuses[folderID]?.state == "syncing")
        }

        @MainActor
        @Test("A refusal still raises the error when nothing is syncing (#635)")
        func aRefusalRaisesTheError() async throws {
            let folderID = "issue635-refused-\(UUID().uuidString)"
            let requests = OSAllocatedUnfairLock(initialState: 0)
            let manager = SyncthingManager(folderRescans: FolderRescans(environment: .init(rescan: { id in
                guard id == folderID else { return nil }
                requests.withLock { $0 += 1 }
                return "rescan: the engine refused"
            })))
            let folderURL = try await Self.startWithAFolder(manager, folderID)
            defer {
                manager.stop()
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: folderURL)
            }
            try #require(await waitUntil { manager.folderStatuses[folderID]?.state == "idle" })
            try #require(!manager.isAnySyncing)

            await manager.performForegroundSync()
            #expect(requests.withLock { $0 } == 1)
            #expect(manager.error == "rescan: the engine refused")
            #expect(manager.userError != nil)
        }
    }
}
