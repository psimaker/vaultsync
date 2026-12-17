import Foundation
import os
import Testing
@testable import VaultSync

extension EngineBridgeSuites {
    /// Syncthing runs no filesystem watcher on iOS, so each conflict action
    /// that changed a file asks for a rescan of its folder, off the main actor,
    /// as Restore Note does; a refusal changed nothing and asks for none (#635).
    @Suite("Conflict actions ask for a rescan (#635)")
    struct Issue635ConflictActionRescanTests {
        struct RescanRequest: Equatable, Sendable {
            let folderID: String
            let onMainThread: Bool
        }

        static func copyName(_ stem: String) -> String {
            "\(stem).sync-conflict-20261217-120000-GZOZEW2.md"
        }

        @MainActor
        @Test("Keep Current Note, Keep Conflict Copy, Keep Both and Delete Conflict Copy each ask for one rescan (#635)")
        func eachActionAsksForARescan() async throws {
            TestSupport.resetSyncthingState()
            let manager = SyncthingManager()
            await manager.start()
            try #require(manager.isRunning)
            let folderID = "issue635-\(UUID().uuidString)"
            let folderURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("vaultsync-tests", isDirectory: true)
                .appendingPathComponent(folderID, isDirectory: true)
            try? FileManager.default.removeItem(at: folderURL)
            let requests = OSAllocatedUnfairLock(initialState: [RescanRequest]())
            SyncthingManager._testRescanAfterConflictAction.withLock {
                $0 = { id in
                    requests.withLock { $0.append(RescanRequest(folderID: id, onMainThread: Thread.isMainThread)) }
                    return nil
                }
            }
            defer {
                SyncthingManager._testRescanAfterConflictAction.withLock { $0 = nil }
                manager.stop()
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: folderURL)
            }
            #expect(SyncBridgeService.addFolder(id: folderID, label: "Issue 635", path: folderURL.path) == nil)
            try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: folderURL))
            for (name, text) in [
                ("Keep.md", "the note"), (Self.copyName("Keep"), "an edit"),
                ("Take.md", "the note"), (Self.copyName("Take"), "an edit"),
                ("Both.md", "the note"), (Self.copyName("Both"), "an edit"),
                (Self.copyName("Gone"), "an edit"),
            ] {
                try text.write(to: folderURL.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }

            // Refused: the note is gone, so the copy stays and nothing changed.
            let refused = manager.resolveConflict(folderID: folderID, conflictFileName: Self.copyName("Gone"), keepConflict: false)
            #expect(refused == SyncBridgeService.conflictNoteMissingRefusal)

            let both = SyncthingManager.ConflictInfo(
                originalPath: "Both.md",
                conflictPath: Self.copyName("Both"),
                conflictDate: "20261217-120000",
                deviceShortID: "GZOZEW2"
            )
            let actions: [(String, () -> String?)] = [
                ("Keep Current Note", { manager.resolveConflict(folderID: folderID, conflictFileName: Self.copyName("Keep"), keepConflict: false) }),
                ("Keep Conflict Copy", { manager.resolveConflict(folderID: folderID, conflictFileName: Self.copyName("Take"), keepConflict: true) }),
                ("Keep Both", { manager.keepBothConflict(folderID: folderID, conflict: both).error }),
                ("Delete Conflict Copy", { manager.deleteConflictCopyOfMissingNote(folderID: folderID, conflictFileName: Self.copyName("Gone")) }),
            ]
            // Only this folder's requests: another test's action may ask late.
            let ownRequests = { requests.withLock { $0.filter { $0.folderID == folderID } } }
            for (index, (name, act)) in actions.enumerated() {
                #expect(act() == nil, "\(name)")
                let deadline = Date().addingTimeInterval(30)
                while ownRequests().count <= index && Date() < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                }
                #expect(ownRequests().count == index + 1, "\(name) asks for one rescan")
            }
            #expect(ownRequests() == Array(repeating: RescanRequest(folderID: folderID, onMainThread: false), count: actions.count))
            #expect(!FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(Self.copyName("Gone")).path))
        }
    }
}
