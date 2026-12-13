import Foundation
import Testing
@testable import VaultSync

extension EngineBridgeSuites {
    /// The copies of a note that is gone hold its text: "Always skip on this
    /// iPhone" writes no filter for such a note and keeps its copy (#604,
    /// decision 106).
    @Suite("A skip of a deleted note leaves the filters and its conflict copy (#604)")
    struct Issue604SkipOfADeletedNoteTests {

        @MainActor
        @Test("Skipping a note that is gone leaves the filters as they were and keeps its conflict copy")
        func skipOfADeletedNoteChangesNothing() async throws {
            TestSupport.resetSyncthingState()
            let manager = SyncthingManager()
            await manager.start()
            defer {
                manager.stop()
                TestSupport.resetSyncthingState()
            }
            #expect(manager.isRunning)

            let folderID = "issue604-skip-\(UUID().uuidString)"
            let folderURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("vaultsync-tests", isDirectory: true)
                .appendingPathComponent(folderID, isDirectory: true)
            try? FileManager.default.removeItem(at: folderURL)
            defer { try? FileManager.default.removeItem(at: folderURL) }
            // The bridge's add, not the manager's: the manager writes the
            // default filters two seconds later, which would move them under
            // this test.
            #expect(SyncBridgeService.addFolder(id: folderID, label: "Issue 604", path: folderURL.path) == nil)
            try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: folderURL))

            #expect(manager.addIgnorePatterns(["kept-rule"], folderID: folderID) == nil)
            let before = try #require(manager.ignorePatterns(folderID: folderID))

            let note = "Note.md"
            let copy = "Note.sync-conflict-20261211-072541-GZOZEW2.md"
            try "the edit made here".write(to: folderURL.appendingPathComponent(copy), atomically: true, encoding: .utf8)

            let outcome = await manager.skipFileAndCleanupConflicts(folderID: folderID, originalPath: note)
            #expect(outcome.error != nil, "a skip of a note that is gone must be refused")
            #expect(outcome.refusal == .noteMissing)
            #expect(outcome.removedConflicts == 0)
            #expect(ConflictLabels.skipOutcome(
                error: outcome.error,
                refusal: outcome.refusal,
                removed: outcome.removedConflicts,
                originalPath: note
            ) == .refused(.init(
                title: "Nothing Changed",
                message: "The note no longer exists on this iPhone, so it was not skipped, and the conflict copies on this iPhone were kept."
            ), then: .reload))
            let after = try #require(manager.ignorePatterns(folderID: folderID))
            #expect(after == before)
            #expect(try String(contentsOf: folderURL.appendingPathComponent(copy), encoding: .utf8) == "the edit made here")
            #expect(!FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(note).path))
        }
    }
}
