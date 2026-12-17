import Foundation
import os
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

        /// Lists the folder in `manager`, whose conflict list is read per
        /// listed folder.
        @MainActor
        private static func listFolder(_ manager: SyncthingManager, _ folderID: String, _ folderURL: URL) throws {
            let json = #"[{"id":"\#(folderID)","label":"Issue 604","path":"\#(folderURL.path)","type":"sendreceive","paused":false,"deviceIDs":[]}]"#
            manager._testSetFolders(try JSONDecoder().decode([SyncthingManager.FolderInfo].self, from: Data(json.utf8)))
        }

        /// The copies the manager lists for the folder, by name.
        @MainActor
        private static func listedCopies(_ manager: SyncthingManager, _ folderID: String) -> Set<String> {
            Set((manager.conflictFiles[folderID] ?? []).map { ($0.conflictPath as NSString).lastPathComponent })
        }

        struct RescanRequest: Equatable, Sendable {
            let folderID: String
            let onMainThread: Bool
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

        @MainActor
        @Test("Restore asks for a rescan of the folder off the main actor, and a failed rescan keeps its success")
        func restoreAsksForARescan() async throws {
            let manager = SyncthingManager()
            let (folderID, folderURL) = try await Self.startWithAFolder(manager, "rescan")
            let requests = OSAllocatedUnfairLock(initialState: [RescanRequest]())
            SyncthingManager._testRescanAfterConflictAction.withLock {
                $0 = { id in
                    requests.withLock { $0.append(RescanRequest(folderID: id, onMainThread: Thread.isMainThread)) }
                    return "rescan refused"
                }
            }
            defer {
                SyncthingManager._testRescanAfterConflictAction.withLock { $0 = nil }
                manager.stop()
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: folderURL)
            }
            try "the edit made here".write(to: folderURL.appendingPathComponent(Self.copy), atomically: true, encoding: .utf8)

            let restore = manager.restoreNoteFromConflictCopy(folderID: folderID, conflictFileName: Self.copy)
            #expect(restore == nil)
            #expect(ConflictLabels.outcome(of: .restoreNote, bridgeAnswer: restore, noteName: Self.note)
                == .done(message: "The note 'Note.md' was restored from the conflict copy."))

            // Only this folder's requests: another test's restore may ask late.
            let ownRequests = { requests.withLock { $0.filter { $0.folderID == folderID } } }
            let deadline = Date().addingTimeInterval(30)
            while ownRequests().isEmpty && Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(ownRequests() == [RescanRequest(folderID: folderID, onMainThread: false)])
            #expect(try Self.text(folderURL.appendingPathComponent(Self.note)) == "the edit made here")
        }

        /// The list the manager last read is set before each action; a copy
        /// put on disk after it shows whether a refusal read the list again.
        @MainActor
        @Test("The conflict list is read again after Restore, after Delete and after a refusal")
        func conflictListIsReadAgainAfterEachAnswer() async throws {
            let manager = SyncthingManager()
            let (folderID, folderURL) = try await Self.startWithAFolder(manager, "list")
            defer {
                manager.stop()
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: folderURL)
            }
            try Self.listFolder(manager, folderID, folderURL)
            let copyURL = folderURL.appendingPathComponent(Self.copy)

            // Restore: the copy is the note now, so the note has no conflict left.
            try "the edit made here".write(to: copyURL, atomically: true, encoding: .utf8)
            manager._testSetConflictFiles([folderID: [Self.conflict]])
            #expect(manager.restoreNoteFromConflictCopy(folderID: folderID, conflictFileName: Self.copy) == nil)
            #expect(Self.listedCopies(manager, folderID).isEmpty)

            // A refusal: the note exists again, and a second copy arrived
            // after the list was last read.
            try "another edit".write(to: copyURL, atomically: true, encoding: .utf8)
            manager._testSetConflictFiles([folderID: [Self.conflict]])
            let second = "Note.sync-conflict-20261212-080000-GZOZEW2.md"
            try "a later edit".write(to: folderURL.appendingPathComponent(second), atomically: true, encoding: .utf8)
            #expect(manager.restoreNoteFromConflictCopy(folderID: folderID, conflictFileName: Self.copy)
                == SyncBridgeService.conflictNoteExistsRefusal)
            #expect(Self.listedCopies(manager, folderID) == [Self.copy, second])

            // Delete: a copy whose note is gone, the only one listed for it.
            let otherCopy = "Other.sync-conflict-20261211-072541-GZOZEW2.md"
            try "an edit of another note".write(to: folderURL.appendingPathComponent(otherCopy), atomically: true, encoding: .utf8)
            manager._testSetConflictFiles([folderID: [
                SyncthingManager.ConflictInfo(
                    originalPath: "Other.md",
                    conflictPath: otherCopy,
                    conflictDate: "20261211-072541",
                    deviceShortID: "GZOZEW2"
                )
            ]])
            #expect(manager.deleteConflictCopyOfMissingNote(folderID: folderID, conflictFileName: otherCopy) == nil)
            #expect(Self.listedCopies(manager, folderID) == [Self.copy, second])
        }
    }
}
