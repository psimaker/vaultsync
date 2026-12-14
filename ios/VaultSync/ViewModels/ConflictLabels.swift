import Foundation

/// The words of the conflict list and the comparison (#544, decision 103).
/// Syncthing names a conflict copy after the device whose change won, wherever
/// the copy was made, so a side is named by its role and only that change is named.
struct ConflictLabels: Equatable, Sendable {

    /// Who made the change that won against the copy's text.
    enum Source: Equatable, Sendable {
        case thisIPhone
        case device(name: String)
        /// No paired device has this name: another VaultSync's folder index,
        /// or an earlier index of this iPhone's own (decision 087).
        case id(String)
    }

    enum Side: CaseIterable {
        /// The file under the note's own name.
        case note
        /// The `.sync-conflict-` file.
        case copy
    }

    /// What the bridge is asked to do for a choice.
    enum BridgeCall: Equatable {
        case resolve(keepConflict: Bool)
        case keepBoth
        case restoreNote
        case deleteCopyOfMissingNote
    }

    enum Choice: CaseIterable {
        case keepBoth
        case keepNote
        case keepCopy
        /// The note no longer exists: the copy gets its name (#604).
        case restoreNote
        /// The note no longer exists: the copy and its text go (#604).
        case deleteCopy
    }

    let source: Source

    init(deviceShortID: String, thisDevice: Bool, pairedDevices: [(deviceID: String, name: String)]) {
        if thisDevice {
            source = .thisIPhone
            return
        }
        let matches = pairedDevices.filter { Self.shortID(ofDeviceID: $0.deviceID) == deviceShortID }
        if matches.count == 1, let name = matches.first?.name, !name.isEmpty {
            source = .device(name: name)
        } else {
            source = .id(deviceShortID)
        }
    }

    init(conflict: SyncthingManager.ConflictInfo, devices: [SyncthingManager.DeviceInfo]) {
        self.init(
            deviceShortID: conflict.deviceShortID,
            thisDevice: conflict.thisDevice,
            pairedDevices: devices.map { (deviceID: $0.deviceID, name: $0.name) }
        )
    }

    /// The short ID Syncthing writes into a conflict copy's name for a change
    /// of this device: the first seven characters of its ID.
    static func shortID(ofDeviceID deviceID: String) -> String {
        String(deviceID.uppercased().filter { $0 != "-" }.prefix(7))
    }

    var attribution: String {
        switch source {
        case .thisIPhone:
            L10n.tr("In conflict with a change from this iPhone")
        case .device(let name):
            L10n.fmt("In conflict with a change from “%@”", name)
        case .id(let id):
            L10n.fmt("In conflict with a change made under the ID %@", id)
        }
    }

    func listSubtitle(date: String) -> String {
        date + " · " + attribution
    }

    // MARK: - The two files

    static func title(_ side: Side) -> String {
        switch side {
        case .note: L10n.tr("Current Note")
        case .copy: L10n.tr("Conflict Copy")
        }
    }

    static func systemImage(_ side: Side) -> String {
        switch side {
        case .note: "doc.text"
        case .copy: "doc.on.doc"
        }
    }

    static func relativePath(_ side: Side, of conflict: SyncthingManager.ConflictInfo) -> String {
        switch side {
        case .note: conflict.originalPath
        case .copy: conflict.conflictPath
        }
    }

    /// The line diff marks lines only in the copy as added, lines only in the note as removed.
    static var legendAccessibilityLabel: String {
        L10n.tr("Added lines are only in the conflict copy; removed lines are only in the current note.")
    }

    // MARK: - The three choices

    static func bridgeCall(_ choice: Choice) -> BridgeCall {
        switch choice {
        case .keepBoth: .keepBoth
        case .keepNote: .resolve(keepConflict: false)
        case .keepCopy: .resolve(keepConflict: true)
        case .restoreNote: .restoreNote
        case .deleteCopy: .deleteCopyOfMissingNote
        }
    }

    static func buttonTitle(_ choice: Choice) -> String {
        switch choice {
        case .keepBoth: L10n.tr("Keep Both")
        case .keepNote: L10n.tr("Keep Current Note")
        case .keepCopy: L10n.tr("Keep Conflict Copy")
        case .restoreNote: L10n.tr("Restore Note")
        case .deleteCopy: L10n.tr("Delete Conflict Copy")
        }
    }

    static func systemImage(_ choice: Choice) -> String {
        switch choice {
        case .keepBoth: "square.on.square"
        case .keepNote: systemImage(.note)
        case .keepCopy: systemImage(.copy)
        case .restoreNote: "arrow.uturn.backward"
        case .deleteCopy: "trash"
        }
    }

    /// The choices that discard nothing confirm with a plain button, the
    /// others with a destructive one.
    static func isDestructive(_ choice: Choice) -> Bool {
        switch choice {
        case .keepBoth, .restoreNote: false
        case .keepNote, .keepCopy, .deleteCopy: true
        }
    }

    static func hint(_ choice: Choice) -> String {
        switch choice {
        case .keepBoth: L10n.tr("Keeps the note and gives the conflict copy a new name.")
        case .keepNote: L10n.tr("Deletes the conflict copy.")
        case .keepCopy: L10n.tr("Replaces the note's text with the conflict copy's and deletes the copy.")
        case .restoreNote: L10n.tr("Creates the note again from the conflict copy.")
        case .deleteCopy: L10n.tr("Deletes the conflict copy and its text. The note is not restored.")
        }
    }

    static func confirmation(_ choice: Choice) -> String {
        switch choice {
        case .keepBoth:
            L10n.tr("The note stays as it is, and the conflict copy is kept under a new name. Nothing is discarded.")
        case .keepNote:
            L10n.tr("This permanently deletes the conflict copy.")
        case .keepCopy:
            L10n.tr("This replaces the note's text with the conflict copy's. The note's current text is discarded.")
        case .restoreNote:
            L10n.tr("This creates the note again from the conflict copy, and the note syncs to your other devices again. Nothing is discarded.")
        case .deleteCopy:
            L10n.tr("This permanently deletes the conflict copy and its text. The note is not restored, and your other devices may not have this text either.")
        }
    }

    /// `renamedTo` is read for Keep Both only.
    static func result(_ choice: Choice, noteName: String, renamedTo: String = "") -> String {
        switch choice {
        case .keepBoth:
            L10n.fmt("Both versions were kept.\n\nThe note is still '%@'.\nThe conflict copy was renamed to '%@'.", noteName, renamedTo)
        case .keepNote:
            L10n.fmt("The note '%@' was kept, and this conflict copy was deleted.", noteName)
        case .keepCopy:
            L10n.fmt("The note '%@' now holds the conflict copy's text.", noteName)
        case .restoreNote:
            L10n.fmt("The note '%@' was restored from the conflict copy.", noteName)
        case .deleteCopy:
            L10n.fmt("The conflict copy was deleted, and the note '%@' was not restored.", noteName)
        }
    }

    // MARK: - A copy whose note no longer exists (#604, decision 106)

    static var noteMissing: String {
        L10n.tr("This note no longer exists on this iPhone.")
    }

    static var copyTooLargeToShowTitle: String {
        L10n.tr("Too Large to Show")
    }

    static func copyTooLargeToShow(copySize: String, bound: String) -> String {
        L10n.fmt(
            "This note no longer exists on this iPhone, and its conflict copy is %@, above the %@ VaultSync loads for a comparison. Open the copy in Obsidian to read it, or restore the note from it below.",
            copySize, bound
        )
    }

    // MARK: - What an action ends with

    typealias Refusal = SyncBridgeService.ConflictRefusal

    struct AlertText: Equatable, Sendable {
        let title: String
        let message: String
    }

    /// How a choice ends: its result, a refusal that changed nothing (the
    /// page then reloads), or a failure as every other error is shown.
    enum Outcome: Equatable, Sendable {
        case done(message: String)
        case refused(AlertText)
        case failed(message: String)
    }

    /// `bridgeAnswer` is nil when the bridge did what was asked.
    static func outcome(of choice: Choice, bridgeAnswer: String?, noteName: String, renamedTo: String = "") -> Outcome {
        guard let bridgeAnswer else {
            return .done(message: result(choice, noteName: noteName, renamedTo: renamedTo))
        }
        if let refusal = Refusal(bridgeAnswer: bridgeAnswer) {
            return .refused(AlertText(title: L10n.tr("Nothing Changed"), message: refusalMessage(refusal)))
        }
        return .failed(message: SyncUserError.from(
            rawMessage: bridgeAnswer,
            fallbackTitle: L10n.tr("Conflict Resolution Failed")
        ).userVisibleDescription)
    }

    private static func refusalMessage(_ refusal: Refusal) -> String {
        switch refusal {
        case .noteMissing: L10n.tr("The note no longer exists on this iPhone, so the conflict copy was kept.")
        case .noteExists: L10n.tr("The note exists again on this iPhone, so the conflict copy was kept.")
        case .noteNotRegular: L10n.tr("The note on this iPhone changed while this page was open, so nothing was changed.")
        // Only the skip refuses for its filter lines (#617).
        case .filterCannotNameNote:
            L10n.tr("The note's name can't be written as a sync filter, so it was not skipped, and the conflict copies on this iPhone were kept.")
        case .filtersDoNotLoad:
            L10n.tr("The sync filters can't be read, so the note was not skipped, and the conflict copies on this iPhone were kept. Check them in Sync Filters.")
        case .filterKeepsNote:
            L10n.tr("A sync filter keeps the note or its conflict copies syncing, so the note was not skipped, and the conflict copies on this iPhone were kept. Check them in Sync Filters.")
        case .filterTooWide:
            L10n.tr("A filter for this note would also stop other files from syncing, so it was not skipped, and the conflict copies on this iPhone were kept.")
        case .filterNotConfirmed:
            L10n.tr("The new sync filter could not be confirmed, so the note was not skipped, and the conflict copies on this iPhone were kept. Try again when the vault is syncing.")
        }
    }

    /// What a refused skip that removed nothing says.
    private static func skipRefusalMessage(_ refusal: Refusal) -> String {
        switch refusal {
        case .noteMissing:
            L10n.tr("The note no longer exists on this iPhone, so it was not skipped, and the conflict copies on this iPhone were kept.")
        case .noteExists, .noteNotRegular:
            refusalMessage(.noteNotRegular)
        case .filterCannotNameNote, .filtersDoNotLoad, .filterKeepsNote, .filterTooWide, .filterNotConfirmed:
            refusalMessage(refusal)
        }
    }

    /// What the page does once a refusal's alert is read (#604).
    enum AfterRefusal: Equatable, Sendable {
        /// Nothing was removed: the page loads what is there now.
        case reload
        /// A copy was removed and may be the one shown: the page closes, as
        /// after a finished skip.
        case close
    }

    /// How "Always skip on this iPhone" ends.
    enum SkipOutcome: Equatable, Sendable {
        case skipped(message: String)
        case refused(AlertText, then: AfterRefusal)
        case failed(message: String)
    }

    /// A refused skip says that copies were kept and is titled "Nothing
    /// Changed" only when none was removed; after one that removed a copy the
    /// page closes instead of loading again.
    static func skipOutcome(error: SyncUserError?, refusal: Refusal?, removed: Int, originalPath: String) -> SkipOutcome {
        if let refusal {
            guard removed > 0 else {
                return .refused(AlertText(title: L10n.tr("Nothing Changed"), message: skipRefusalMessage(refusal)), then: .reload)
            }
            let reason = refusal == .noteMissing
                ? L10n.tr("The note no longer exists on this iPhone, so it was not skipped.")
                : L10n.tr("The note on this iPhone changed while this page was open, so it was not skipped.")
            let message = [reason, removedCopies(removed), L10n.tr("The remaining conflict copies were kept.")]
                .joined(separator: "\n\n")
            return .refused(AlertText(title: L10n.tr("Not Skipped"), message: message), then: .close)
        }
        if let error {
            return .failed(message: error.message)
        }
        let base = L10n.fmt(
            "'%@' and its conflict copies will no longer sync to this iPhone. You can undo this in Sync Filters.",
            originalPath
        )
        return .skipped(message: removed > 0 ? base + "\n\n" + removedCopies(removed) : base)
    }

    private static func removedCopies(_ removed: Int) -> String {
        removed == 1
            ? L10n.tr("1 existing conflict copy was removed.")
            : L10n.fmt("%d existing conflict copies were removed.", removed)
    }
}
