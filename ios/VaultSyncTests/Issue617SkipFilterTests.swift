import Foundation
import Testing
@testable import VaultSync

extension EngineBridgeSuites {
    /// "Always skip on this iPhone" writes the two lines the bridge builds,
    /// which filter the note and its conflict copies and nothing else, and
    /// removes only the copies they filter, once they are in force; a skip
    /// the bridge cannot write exactly is refused with a whole text and
    /// changes nothing (#617, decision 108).
    @Suite("The skip filters only the note and its copies (#617)")
    struct Issue617SkipFilterTests {

        private static func makeFolder(_ folderID: String) async throws -> URL {
            let folderURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("vaultsync-tests", isDirectory: true)
                .appendingPathComponent(folderID, isDirectory: true)
            try? FileManager.default.removeItem(at: folderURL)
            // The bridge's add, not the manager's: the manager writes the
            // default filters two seconds later, which would move them under
            // this test.
            #expect(SyncBridgeService.addFolder(id: folderID, label: "Issue 617", path: folderURL.path) == nil)
            try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: folderURL))
            return folderURL
        }

        private static func write(_ name: String, in folderURL: URL) throws {
            try name.write(to: folderURL.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        @MainActor
        @Test("A skip of a name with pattern characters writes the bridge's lines and removes only its own copy")
        func skipWritesTheBridgesLines() async throws {
            TestSupport.resetSyncthingState()
            let manager = SyncthingManager()
            await manager.start()
            defer {
                manager.stop()
                TestSupport.resetSyncthingState()
            }
            #expect(manager.isRunning)

            let folderID = "issue617-skip-\(UUID().uuidString)"
            let folderURL = try await Self.makeFolder(folderID)
            defer { try? FileManager.default.removeItem(at: folderURL) }
            #expect(manager.addIgnorePatterns(["kept-rule"], folderID: folderID) == nil)

            let note = "Plan [1].md"
            let copy = "Plan [1].sync-conflict-20261213-101500-ABCDEFG.md"
            let other = "Plan 1.md"
            let otherCopy = "Plan 1.sync-conflict-20261213-101500-ABCDEFG.md"
            for name in [note, copy, other, otherCopy] {
                try Self.write(name, in: folderURL)
            }

            let outcome = await manager.skipFileAndCleanupConflicts(folderID: folderID, originalPath: note)
            #expect(outcome.error == nil, "skip failed: \(outcome.error?.message ?? "")")
            #expect(outcome.refusal == nil)
            #expect(outcome.removedConflicts == 1)
            let patterns = try #require(manager.ignorePatterns(folderID: folderID))
            #expect(patterns == ["kept-rule", #"/Plan \[1\].md"#, #"/Plan \[1\].sync-conflict-*.md"#])
            #expect(!FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(copy).path))
            for name in [note, other, otherCopy] {
                #expect(FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(name).path), "\(name)")
            }
            let entries = SkipFamilyGrouping.group(customLines: patterns)
            #expect(entries.map(\.original) == ["kept-rule", note])
        }

        @MainActor
        @Test("Each refusal of the skip's lines is the bridge's whole text, and changes nothing")
        func refusalsAreTheBridgesTexts() async throws {
            TestSupport.resetSyncthingState()
            let manager = SyncthingManager()
            await manager.start()
            defer {
                manager.stop()
                TestSupport.resetSyncthingState()
            }
            #expect(manager.isRunning)

            let copySuffix = ".sync-conflict-20261213-101500-ABCDEFG.md"
            let cases: [(note: String, filters: [String], extra: [String], answer: String, refusal: SyncBridgeService.ConflictRefusal)] = [
                ("Line\nBreak.md", ["kept-rule"], [], SyncBridgeService.skipFilterNameRefusal, .filterCannotNameNote),
                ("Note.md", ["#include missing.txt"], [], SyncBridgeService.skipFilterParseRefusal, .filtersDoNotLoad),
                ("Note.md", ["!Note.md"], [], SyncBridgeService.skipFilterKeepsRefusal, .filterKeepsNote),
                ("Note.md", ["kept-rule"], ["Note.sync-conflict-notes.md"], SyncBridgeService.skipFilterWiderRefusal, .filterTooWide),
            ]
            for item in cases {
                let folderID = "issue617-refusal-\(UUID().uuidString)"
                let folderURL = try await Self.makeFolder(folderID)
                defer { try? FileManager.default.removeItem(at: folderURL) }
                #expect(manager.addIgnorePatterns(item.filters, folderID: folderID) == nil)
                let before = try #require(manager.ignorePatterns(folderID: folderID))
                let copy = String(item.note.dropLast(3)) + copySuffix
                for name in [item.note, copy] + item.extra {
                    try Self.write(name, in: folderURL)
                }

                let raw = SyncBridgeService.skipFileWriteFilters(folderID: folderID, originalPath: item.note)
                #expect(raw.error == item.answer, "the bridge's answer for \(item.answer)")
                #expect(raw.added.isEmpty)
                #expect(SyncBridgeService.ConflictRefusal(bridgeAnswer: raw.error ?? "") == item.refusal)

                let outcome = await manager.skipFileAndCleanupConflicts(folderID: folderID, originalPath: item.note)
                #expect(outcome.refusal == item.refusal)
                #expect(outcome.removedConflicts == 0)
                guard case .refused(let text, then: .reload) = ConflictLabels.skipOutcome(
                    error: outcome.error,
                    refusal: outcome.refusal,
                    removed: outcome.removedConflicts,
                    originalPath: item.note
                ) else {
                    Issue.record("the skip for \(item.answer) did not end as a refusal that changed nothing")
                    continue
                }
                #expect(text.title == "Nothing Changed")
                #expect(try #require(manager.ignorePatterns(folderID: folderID)) == before)
                for name in [item.note, copy] + item.extra {
                    #expect(FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(name).path), "\(item.answer): \(name)")
                }
            }
        }

        /// iOS's filters fold case, so the copies' line would also take a file
        /// whose name differs from a copy's only in case, which is no copy of
        /// the note by its name.
        @MainActor
        @Test("A file named like a copy in other case is refused as too wide, and nothing changes")
        func caseVariantIsRefusedAsTooWide() async throws {
            TestSupport.resetSyncthingState()
            let manager = SyncthingManager()
            await manager.start()
            defer {
                manager.stop()
                TestSupport.resetSyncthingState()
            }
            #expect(manager.isRunning)

            let folderID = "issue617-case-\(UUID().uuidString)"
            let folderURL = try await Self.makeFolder(folderID)
            defer { try? FileManager.default.removeItem(at: folderURL) }
            #expect(manager.addIgnorePatterns(["kept-rule"], folderID: folderID) == nil)
            let before = try #require(manager.ignorePatterns(folderID: folderID))
            let note = "Note.md"
            let other = "NOTE.sync-conflict-20261213-101500-ABCDEFG.md"
            for name in [note, other] {
                try Self.write(name, in: folderURL)
            }

            let raw = SyncBridgeService.skipFileWriteFilters(folderID: folderID, originalPath: note)
            #expect(raw.error == SyncBridgeService.skipFilterWiderRefusal)
            let outcome = await manager.skipFileAndCleanupConflicts(folderID: folderID, originalPath: note)
            #expect(outcome.refusal == .filterTooWide)
            #expect(outcome.removedConflicts == 0)
            #expect(try #require(manager.ignorePatterns(folderID: folderID)) == before)
            for name in [note, other] {
                #expect(FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(name).path), "\(name)")
            }
        }

        /// A paused vault scans nothing, so the skip could not confirm its
        /// lines in force before the copies go: it writes nothing.
        @MainActor
        @Test("A skip in a paused vault is refused with the bridge's whole text, and nothing changes")
        func pausedVaultIsNotSkipped() async throws {
            TestSupport.resetSyncthingState()
            let manager = SyncthingManager()
            await manager.start()
            defer {
                manager.stop()
                TestSupport.resetSyncthingState()
            }
            #expect(manager.isRunning)

            let folderID = "issue617-paused-\(UUID().uuidString)"
            let folderURL = try await Self.makeFolder(folderID)
            defer { try? FileManager.default.removeItem(at: folderURL) }
            #expect(manager.addIgnorePatterns(["kept-rule"], folderID: folderID) == nil)
            let before = try #require(manager.ignorePatterns(folderID: folderID))
            let note = "Note.md"
            let copy = "Note.sync-conflict-20261213-101500-ABCDEFG.md"
            for name in [note, copy] {
                try Self.write(name, in: folderURL)
            }
            #expect(SyncBridgeService.setFolderPaused(folderID: folderID, paused: true) == nil)

            let raw = SyncBridgeService.skipFileWriteFilters(folderID: folderID, originalPath: note)
            #expect(raw.error == SyncBridgeService.skipFilterNotInForceRefusal)
            #expect(raw.added.isEmpty)
            let outcome = await manager.skipFileAndCleanupConflicts(folderID: folderID, originalPath: note)
            #expect(outcome.refusal == .filterNotConfirmed)
            #expect(outcome.removedConflicts == 0)
            #expect(ConflictLabels.skipOutcome(
                error: outcome.error,
                refusal: outcome.refusal,
                removed: outcome.removedConflicts,
                originalPath: note
            ) == .refused(.init(
                title: "Nothing Changed",
                message: "The new sync filter could not be confirmed, so the note was not skipped, and the conflict copies on this iPhone were kept. Try again when the vault is syncing."
            ), then: .reload))
            #expect(try #require(manager.ignorePatterns(folderID: folderID)) == before)
            for name in [note, copy] {
                #expect(FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(name).path), "\(name)")
            }
        }
    }
}
