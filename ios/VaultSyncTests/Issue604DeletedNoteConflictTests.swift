import Foundation
import Testing
@testable import VaultSync

extension EngineBridgeSuites {
    /// A conflict copy whose note no longer exists, against the real bridge:
    /// the answers the app compares with are the bridge's, and the actions
    /// act only on the state the page showed (#604, decision 106).
    @Suite("A conflict copy of a deleted note against the bridge (#604)")
    struct Issue604DeletedNoteConflictTests {
        static let note = "Note.md"
        static let copy = "Note.sync-conflict-20261211-072541-GZOZEW2.md"
        static let conflict = SyncthingManager.ConflictInfo(
            originalPath: note,
            conflictPath: copy,
            conflictDate: "20261211-072541",
            deviceShortID: "GZOZEW2"
        )

        /// Starts `manager` and adds an empty folder through the bridge.
        @MainActor
        private static func startWithAFolder(_ manager: SyncthingManager, _ label: String) async throws -> (String, URL) {
            TestSupport.resetSyncthingState()
            await manager.start()
            try #require(manager.isRunning)
            let folderID = "issue604-\(label)-\(UUID().uuidString)"
            let folderURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("vaultsync-tests", isDirectory: true)
                .appendingPathComponent(folderID, isDirectory: true)
            try? FileManager.default.removeItem(at: folderURL)
            #expect(SyncBridgeService.addFolder(id: folderID, label: "Issue 604", path: folderURL.path) == nil)
            try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: folderURL))
            return (folderID, folderURL)
        }

        private static func text(_ url: URL) throws -> String {
            try String(contentsOf: url, encoding: .utf8)
        }

        @MainActor
        @Test("The bridge's answers are the ones the app compares with, and each refusal leaves both files as they were")
        func bridgeAnswersAreTheAppsConstants() async throws {
            let manager = SyncthingManager()
            let (folderID, folderURL) = try await Self.startWithAFolder(manager, "answers")
            defer {
                manager.stop()
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: folderURL)
            }
            let noteURL = folderURL.appendingPathComponent(Self.note)
            let copyURL = folderURL.appendingPathComponent(Self.copy)
            try "the edit made here".write(to: copyURL, atomically: true, encoding: .utf8)

            // The read of the missing note.
            // `.missing` is parsed from the bridge's whole answer only.
            #expect(SyncBridgeService.readFileContent(folderID: folderID, relPath: Self.note) == .missing)
            let page = ConflictDiffView.readPage(folderID: folderID, conflict: Self.conflict)
            #expect(page == .noteMissing(copy: "the edit made here"))
            #expect(page.choices == [.restoreNote, .deleteCopy])
            #expect(!page.offersSkip)

            // Keeping a note that is gone.
            let keepMissing = manager.resolveConflict(folderID: folderID, conflictFileName: Self.copy, keepConflict: false)
            #expect(keepMissing == SyncBridgeService.conflictNoteMissingRefusal)
            #expect(keepMissing.flatMap(ConflictLabels.Refusal.init(bridgeAnswer:)) == .noteMissing)
            #expect(try Self.text(copyURL) == "the edit made here")

            // Keeping a note whose name holds a directory.
            try FileManager.default.createDirectory(at: noteURL, withIntermediateDirectories: false)
            let keepDirectory = manager.resolveConflict(folderID: folderID, conflictFileName: Self.copy, keepConflict: false)
            #expect(keepDirectory == SyncBridgeService.conflictNoteNotRegularRefusal)
            #expect(keepDirectory.flatMap(ConflictLabels.Refusal.init(bridgeAnswer:)) == .noteNotRegular)
            #expect(try Self.text(copyURL) == "the edit made here")
            try FileManager.default.removeItem(at: noteURL)

            // Restoring and deleting while the note is there.
            try "the note as it is now".write(to: noteURL, atomically: true, encoding: .utf8)
            let restoreOverNote = manager.restoreNoteFromConflictCopy(folderID: folderID, conflictFileName: Self.copy)
            #expect(restoreOverNote == SyncBridgeService.conflictNoteExistsRefusal)
            #expect(restoreOverNote.flatMap(ConflictLabels.Refusal.init(bridgeAnswer:)) == .noteExists)
            let deleteBesideNote = manager.deleteConflictCopyOfMissingNote(folderID: folderID, conflictFileName: Self.copy)
            #expect(deleteBesideNote == SyncBridgeService.conflictNoteExistsRefusal)
            #expect(try Self.text(noteURL) == "the note as it is now")
            #expect(try Self.text(copyURL) == "the edit made here")
        }

        @MainActor
        @Test("Restore gives the copy the note's name; Delete removes the copy and leaves the note missing")
        func restoreAndDeleteThroughTheManager() async throws {
            let manager = SyncthingManager()
            let (folderID, folderURL) = try await Self.startWithAFolder(manager, "act")
            defer {
                manager.stop()
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: folderURL)
            }
            let noteURL = folderURL.appendingPathComponent(Self.note)
            let copyURL = folderURL.appendingPathComponent(Self.copy)
            try "the edit made here".write(to: copyURL, atomically: true, encoding: .utf8)

            let restore = manager.restoreNoteFromConflictCopy(folderID: folderID, conflictFileName: Self.copy)
            #expect(restore == nil)
            #expect(ConflictLabels.outcome(of: .restoreNote, bridgeAnswer: restore, noteName: Self.note)
                == .done(message: "The note 'Note.md' was restored from the conflict copy."))
            #expect(try Self.text(noteURL) == "the edit made here")
            #expect(!FileManager.default.fileExists(atPath: copyURL.path))

            let other = "Other.md"
            let otherCopy = "Other.sync-conflict-20261211-072541-GZOZEW2.md"
            let otherCopyURL = folderURL.appendingPathComponent(otherCopy)
            try "another edit".write(to: otherCopyURL, atomically: true, encoding: .utf8)
            let delete = manager.deleteConflictCopyOfMissingNote(folderID: folderID, conflictFileName: otherCopy)
            #expect(delete == nil)
            #expect(!FileManager.default.fileExists(atPath: otherCopyURL.path))
            #expect(!FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(other).path))
        }

        /// A comparison loaded while the note was there: Keep Current Note is
        /// refused once the note is gone, and the reload shows the copy's page.
        @MainActor
        @Test("From a comparison gone stale, Keep Current Note is refused and the reload offers Restore and Delete")
        func staleComparisonReloadsIntoTheCopysPage() async throws {
            let manager = SyncthingManager()
            let (folderID, folderURL) = try await Self.startWithAFolder(manager, "stale")
            defer {
                manager.stop()
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: folderURL)
            }
            let noteURL = folderURL.appendingPathComponent(Self.note)
            let copyURL = folderURL.appendingPathComponent(Self.copy)
            try "the note".write(to: noteURL, atomically: true, encoding: .utf8)
            try "the edit made here".write(to: copyURL, atomically: true, encoding: .utf8)

            let before = ConflictDiffView.readPage(folderID: folderID, conflict: Self.conflict)
            #expect(before == .comparison(note: "the note", copy: "the edit made here"))

            try FileManager.default.removeItem(at: noteURL)
            let answer = manager.resolveConflict(folderID: folderID, conflictFileName: Self.copy, keepConflict: false)
            #expect(ConflictLabels.outcome(of: .keepNote, bridgeAnswer: answer, noteName: Self.note)
                == .refused(.init(
                    title: "Nothing Changed",
                    message: "The note no longer exists on this iPhone, so the conflict copy was kept."
                )))
            #expect(try Self.text(copyURL) == "the edit made here")

            let after = ConflictDiffView.readPage(folderID: folderID, conflict: Self.conflict)
            #expect(after == .noteMissing(copy: "the edit made here"))
            #expect(after.choices == [.restoreNote, .deleteCopy])
        }
    }
}
