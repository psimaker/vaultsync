import Foundation

/// What the comparison shows for the reads of a note and its conflict copy,
/// which choices it offers, and whether its menu offers the skip (#604,
/// decision 106).
enum ConflictPage: Equatable, Sendable {
    case loading
    /// Both versions read: the comparison and the three ordinary choices.
    case comparison(note: String, copy: String)
    /// A version over the read bound (#184): nothing is shown, the three
    /// choices stay.
    case tooLarge(bytes: Int64)
    /// The note no longer exists and the copy holds its only text here.
    case noteMissing(copy: String)
    /// As `noteMissing`, with the copy over the read bound: the copy cannot
    /// be shown, so it cannot be deleted from here either.
    case noteMissingCopyTooLarge(bytes: Int64)
    /// A read failed: the message, and no choice.
    case failed(String)

    /// Only the read's answer for a missing note gives the pages of a copy
    /// without its note. A failed read wins over an oversized one (#184): a
    /// version nobody could read is never discarded by a choice made blind.
    static func from(
        note: SyncBridgeService.ConflictFileRead,
        copy: SyncBridgeService.ConflictFileRead
    ) -> ConflictPage {
        switch (note, copy) {
        case (.missing, .content(let text)):
            return .noteMissing(copy: text)
        case (.missing, .tooLarge(let bytes)):
            return .noteMissingCopyTooLarge(bytes: bytes)
        default:
            break
        }
        switch (failure(note), failure(copy)) {
        case (let noteError?, let copyError?):
            return .failed(L10n.fmt(
                "Could not read files.\n\n%@\n%@",
                readError(noteError).message,
                readError(copyError).message
            ))
        case (let noteError?, nil):
            return .failed(L10n.fmt("Could not read the current note.\n\n%@", readError(noteError).userVisibleDescription))
        case (nil, let copyError?):
            return .failed(L10n.fmt("Could not read the conflict copy.\n\n%@", readError(copyError).userVisibleDescription))
        case (nil, nil):
            break
        }
        if case .content(let noteText) = note, case .content(let copyText) = copy {
            return .comparison(note: noteText, copy: copyText)
        }
        // Neither read failed and one is over the bound: report the larger
        // size, as Obsidian shows it.
        return .tooLarge(bytes: max(overBound(note), overBound(copy)))
    }

    var choices: [ConflictLabels.Choice] {
        switch self {
        case .comparison, .tooLarge: [.keepBoth, .keepNote, .keepCopy]
        case .noteMissing: [.restoreNote, .deleteCopy]
        case .noteMissingCopyTooLarge: [.restoreNote]
        case .loading, .failed: []
        }
    }

    /// The skip removes the conflict copies without showing them: only on a
    /// page that offers the three ordinary choices.
    var offersSkip: Bool {
        switch self {
        case .comparison, .tooLarge: true
        case .loading, .failed, .noteMissing, .noteMissingCopyTooLarge: false
        }
    }

    /// A read that is no version to show: a failure, or a missing file
    /// outside the pages of a copy without its note.
    private static func failure(_ read: SyncBridgeService.ConflictFileRead) -> String? {
        switch read {
        case .failed(let message): message
        case .missing: SyncBridgeService.readNotFoundMessage
        case .content, .tooLarge: nil
        }
    }

    private static func overBound(_ read: SyncBridgeService.ConflictFileRead) -> Int64 {
        if case .tooLarge(let bytes) = read { return bytes }
        return 0
    }

    private static func readError(_ message: String) -> SyncUserError {
        SyncUserError.from(rawMessage: message, fallbackTitle: L10n.tr("File Read Failed"))
    }
}
