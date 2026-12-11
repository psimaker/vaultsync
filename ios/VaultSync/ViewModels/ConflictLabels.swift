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
    }

    enum Choice: CaseIterable {
        case keepBoth
        case keepNote
        case keepCopy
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
        }
    }

    static func buttonTitle(_ choice: Choice) -> String {
        switch choice {
        case .keepBoth: L10n.tr("Keep Both")
        case .keepNote: L10n.tr("Keep Current Note")
        case .keepCopy: L10n.tr("Keep Conflict Copy")
        }
    }

    static func hint(_ choice: Choice) -> String {
        switch choice {
        case .keepBoth: L10n.tr("Keeps the note and gives the conflict copy a new name.")
        case .keepNote: L10n.tr("Deletes the conflict copy.")
        case .keepCopy: L10n.tr("Replaces the note's text with the conflict copy's and deletes the copy.")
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
        }
    }
}
