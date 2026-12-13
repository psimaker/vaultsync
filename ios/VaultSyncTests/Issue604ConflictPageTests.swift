import Foundation
import Testing
@testable import VaultSync

/// The page of a conflict copy whose note no longer exists, its choices, and
/// the alerts its actions end with, without a view or an engine (#604,
/// decision 106).
@Suite("A conflict copy of a deleted note: page, choices and alerts (#604)")
struct Issue604ConflictPageTests {
    typealias Read = SyncBridgeService.ConflictFileRead

    @Test("Only the bridge's whole answer for a missing entry reads as missing")
    func readOfAMissingEntry() {
        #expect(SyncBridgeService.parseConflictFileRead("error:not found") == .missing)
        #expect(SyncBridgeService.parseConflictFileRead(SyncBridgeService.readNotFoundAnswer) == .missing)
        #expect(SyncBridgeService.parseConflictFileRead("error:not found: Note.md") == .failed("not found: Note.md"))
        #expect(SyncBridgeService.parseConflictFileRead("error:Not Found") == .failed("Not Found"))
        #expect(SyncBridgeService.parseConflictFileRead("error:open Note.md: permission denied") == .failed("open Note.md: permission denied"))
        #expect(SyncBridgeService.parseConflictFileRead("not found") == .content("not found"))
    }

    @Test("A missing note beside a readable copy gives the copy's page with Restore and Delete, and no skip")
    func missingNoteWithACopy() {
        let page = ConflictPage.from(note: .missing, copy: .content("the edit made here"))
        #expect(page == .noteMissing(copy: "the edit made here"))
        #expect(page.choices == [.restoreNote, .deleteCopy])
        #expect(!page.offersSkip)
    }

    @Test("A missing note beside a copy over the bound offers Restore only, and no skip")
    func missingNoteWithALargeCopy() {
        let page = ConflictPage.from(note: .missing, copy: .tooLarge(bytes: 3_000_000))
        #expect(page == .noteMissingCopyTooLarge(bytes: 3_000_000))
        #expect(page.choices == [.restoreNote])
        #expect(!page.offersSkip)
    }

    @Test("A missing note beside a copy that could not be read, or is missing too, keeps the error page")
    func missingNoteWithoutACopy() {
        for copy: Read in [.failed("permission denied"), .missing] {
            let page = ConflictPage.from(note: .missing, copy: copy)
            guard case .failed = page else {
                Issue.record("expected the error page for \(copy), got \(page)")
                continue
            }
            #expect(page.choices.isEmpty)
            #expect(!page.offersSkip)
        }
    }

    @Test("A missing copy beside a note keeps the error page")
    func missingCopy() {
        for note: Read in [.content("# note"), .tooLarge(bytes: 2_000_000)] {
            let page = ConflictPage.from(note: note, copy: .missing)
            guard case .failed = page else {
                Issue.record("expected the error page for \(note), got \(page)")
                continue
            }
            #expect(page.choices.isEmpty)
            #expect(!page.offersSkip)
        }
    }

    /// The page of a copy without its note comes from the read's answer
    /// alone: a failed read whose text says "not found" is a failure.
    @Test("A failed read never gives the page of a copy without its note, whatever its text")
    func failureTextIsNoAnswer() {
        for text in ["not found", SyncBridgeService.readNotFoundAnswer, ""] {
            let page = ConflictPage.from(note: .failed(text), copy: .content("the edit made here"))
            guard case .failed = page else {
                Issue.record("a failed read with the text \(text) gave \(page)")
                continue
            }
            #expect(page.choices.isEmpty)
            #expect(!page.offersSkip)
        }
    }

    @Test("The ordinary pages keep the three choices and the skip; the others offer no skip")
    func ordinaryPages() {
        let comparison = ConflictPage.from(note: .content("a"), copy: .content("b"))
        #expect(comparison == .comparison(note: "a", copy: "b"))
        #expect(comparison.choices == [.keepBoth, .keepNote, .keepCopy])
        #expect(comparison.offersSkip)

        let tooLarge = ConflictPage.from(note: .content("a"), copy: .tooLarge(bytes: 2_000_000))
        #expect(tooLarge.choices == [.keepBoth, .keepNote, .keepCopy])
        #expect(tooLarge.offersSkip)

        #expect(ConflictPage.loading.choices.isEmpty)
        #expect(!ConflictPage.loading.offersSkip)
        #expect(ConflictPage.failed("x").choices.isEmpty)
        #expect(!ConflictPage.failed("x").offersSkip)
    }

    @Test("Restore Note and Delete Conflict Copy: their calls, words and weight")
    func newChoices() {
        #expect(ConflictLabels.bridgeCall(.restoreNote) == .restoreNote)
        #expect(ConflictLabels.buttonTitle(.restoreNote) == "Restore Note")
        #expect(ConflictLabels.hint(.restoreNote) == "Creates the note again from the conflict copy.")
        #expect(ConflictLabels.confirmation(.restoreNote) == "This creates the note again from the conflict copy, and the note syncs to your other devices again. Nothing is discarded.")
        #expect(ConflictLabels.result(.restoreNote, noteName: "note.md") == "The note 'note.md' was restored from the conflict copy.")
        #expect(!ConflictLabels.isDestructive(.restoreNote))

        #expect(ConflictLabels.bridgeCall(.deleteCopy) == .deleteCopyOfMissingNote)
        #expect(ConflictLabels.buttonTitle(.deleteCopy) == "Delete Conflict Copy")
        #expect(ConflictLabels.hint(.deleteCopy) == "Deletes the conflict copy and its text. The note is not restored.")
        #expect(ConflictLabels.confirmation(.deleteCopy) == "This permanently deletes the conflict copy and its text. The note is not restored, and your other devices may not have this text either.")
        #expect(ConflictLabels.result(.deleteCopy, noteName: "note.md") == "The conflict copy was deleted, and the note 'note.md' was not restored.")
        #expect(ConflictLabels.isDestructive(.deleteCopy))

        #expect(!ConflictLabels.isDestructive(.keepBoth))
        #expect(ConflictLabels.isDestructive(.keepNote))
        #expect(ConflictLabels.isDestructive(.keepCopy))
        #expect(ConflictLabels.noteMissing == "This note no longer exists on this iPhone.")
    }

    @Test("A refusal is read from the bridge's whole text only")
    func refusals() {
        #expect(ConflictLabels.Refusal(bridgeAnswer: "original file not found") == .noteMissing)
        #expect(ConflictLabels.Refusal(bridgeAnswer: "original file exists") == .noteExists)
        #expect(ConflictLabels.Refusal(bridgeAnswer: "original file is not a regular file") == .noteNotRegular)
        #expect(ConflictLabels.Refusal(bridgeAnswer: "original file not found: Note.md") == nil)
        #expect(ConflictLabels.Refusal(bridgeAnswer: "stat original: original file exists") == nil)
        #expect(ConflictLabels.Refusal(bridgeAnswer: "") == nil)
    }

    @Test("Each refusal shows one alert that says nothing changed; every other answer keeps today's message")
    func outcomes() {
        #expect(ConflictLabels.outcome(of: .restoreNote, bridgeAnswer: nil, noteName: "note.md")
            == .done(message: "The note 'note.md' was restored from the conflict copy."))
        #expect(ConflictLabels.outcome(of: .keepNote, bridgeAnswer: SyncBridgeService.conflictNoteMissingRefusal, noteName: "note.md")
            == .refused(.init(title: "Nothing Changed", message: "The note no longer exists on this iPhone, so the conflict copy was kept.")))
        for choice: ConflictLabels.Choice in [.restoreNote, .deleteCopy] {
            #expect(ConflictLabels.outcome(of: choice, bridgeAnswer: SyncBridgeService.conflictNoteExistsRefusal, noteName: "note.md")
                == .refused(.init(title: "Nothing Changed", message: "The note exists again on this iPhone, so the conflict copy was kept.")))
        }
        #expect(ConflictLabels.outcome(of: .keepNote, bridgeAnswer: SyncBridgeService.conflictNoteNotRegularRefusal, noteName: "note.md")
            == .refused(.init(title: "Nothing Changed", message: "The note on this iPhone changed while this page was open, so nothing was changed.")))

        let other = "remove conflict file: permission denied"
        let expected = SyncUserError.from(rawMessage: other, fallbackTitle: "Conflict Resolution Failed").userVisibleDescription
        #expect(ConflictLabels.outcome(of: .keepNote, bridgeAnswer: other, noteName: "note.md") == .failed(message: expected))
    }

    @Test("A refused skip is titled Nothing Changed and reloads only when no copy was removed, closes the page otherwise, and never says a removed copy was kept")
    func skipOutcomes() {
        #expect(ConflictLabels.skipOutcome(error: nil, refusal: .noteMissing, removed: 0, originalPath: "Note.md")
            == .refused(.init(
                title: "Nothing Changed",
                message: "The note no longer exists on this iPhone, so it was not skipped, and the conflict copies on this iPhone were kept."
            ), then: .reload))
        #expect(ConflictLabels.skipOutcome(error: nil, refusal: .noteMissing, removed: 2, originalPath: "Note.md")
            == .refused(.init(
                title: "Not Skipped",
                message: "The note no longer exists on this iPhone, so it was not skipped.\n\n2 existing conflict copies were removed.\n\nThe remaining conflict copies were kept."
            ), then: .close))
        #expect(ConflictLabels.skipOutcome(error: nil, refusal: .noteMissing, removed: 1, originalPath: "Note.md")
            == .refused(.init(
                title: "Not Skipped",
                message: "The note no longer exists on this iPhone, so it was not skipped.\n\n1 existing conflict copy was removed.\n\nThe remaining conflict copies were kept."
            ), then: .close))
        #expect(ConflictLabels.skipOutcome(error: nil, refusal: .noteNotRegular, removed: 0, originalPath: "Note.md")
            == .refused(.init(
                title: "Nothing Changed",
                message: "The note on this iPhone changed while this page was open, so nothing was changed."
            ), then: .reload))
        #expect(ConflictLabels.skipOutcome(error: nil, refusal: .noteNotRegular, removed: 1, originalPath: "Note.md")
            == .refused(.init(
                title: "Not Skipped",
                message: "The note on this iPhone changed while this page was open, so it was not skipped.\n\n1 existing conflict copy was removed.\n\nThe remaining conflict copies were kept."
            ), then: .close))

        let base = "'Note.md' and its conflict copies will no longer sync to this iPhone. You can undo this in Sync Filters."
        #expect(ConflictLabels.skipOutcome(error: nil, refusal: nil, removed: 0, originalPath: "Note.md") == .skipped(message: base))
        #expect(ConflictLabels.skipOutcome(error: nil, refusal: nil, removed: 3, originalPath: "Note.md")
            == .skipped(message: base + "\n\n3 existing conflict copies were removed."))

        let error = SyncUserError.from(rawMessage: "write .stignore: permission denied")
        #expect(ConflictLabels.skipOutcome(error: error, refusal: nil, removed: 0, originalPath: "Note.md") == .failed(message: error.message))
    }

    /// The folder's own refusals reach the skip's alert with the message they
    /// had before; only the note's refusals take the new alert.
    @Test("The skip maps the folder's refusals as before and the note's refusals to their kind")
    func skipResultMapping() {
        let gone = SyncthingManager.skipResult(
            bridgeError: "folder directory or marker missing: the folder's directory is gone",
            removed: 0
        )
        #expect(gone.refusal == nil)
        #expect(gone.error == SyncUserError.from(rawMessage: "folder directory or marker missing: the folder's directory is gone"))
        #expect(gone.error?.category == .folderMarkerMissing)

        let notItsDirectory = SyncthingManager.skipResult(
            bridgeError: "folder directory is not the directory this folder synced in",
            removed: 0
        )
        #expect(notItsDirectory.refusal == nil)
        #expect(notItsDirectory.error == SyncUserError.folderNotItsDirectory())

        let unreadable = SyncthingManager.skipResult(bridgeError: "read .stignore: permission denied", removed: 0)
        #expect(unreadable.refusal == nil)
        #expect(unreadable.error == SyncUserError.from(rawMessage: "Could not read current sync filters. Please try again."))

        let missing = SyncthingManager.skipResult(bridgeError: SyncBridgeService.conflictNoteMissingRefusal, removed: 1)
        #expect(missing.refusal == .noteMissing)
        #expect(missing.removedConflicts == 1)

        let notRegular = SyncthingManager.skipResult(bridgeError: SyncBridgeService.conflictNoteNotRegularRefusal, removed: 0)
        #expect(notRegular.refusal == .noteNotRegular)
    }
}
