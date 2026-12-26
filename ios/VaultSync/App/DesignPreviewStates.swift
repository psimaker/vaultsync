import SwiftUI

#if DEBUG
/// States of the home screen, the activity log, the conflict pages and the
/// vault and device pages that no other preview screen reaches, for
/// `DesignPreviewFixture`.
extension DesignPreviewFixture {
    /// Changes the seeded state for the screens that show the app's own pages.
    @MainActor
    static func seedHomeState(of screen: Screen, syncthingManager: SyncthingManager, vaultManager: VaultManager) {
        switch screen {
        case .noAccess:
            vaultManager._testSetAccess(accessible: false, detectedVaults: [], obsidianDirectoryURL: nil)
            syncthingManager._testSetFolders([])
            syncthingManager._testSetFolderStatuses([:])
            syncthingManager._testSetPendingFolders([share("Recipes")])
        case .trouble:
            vaultManager._testSetAccess(
                accessible: true,
                detectedVaults: ["Journal", "Notes", "Work"],
                obsidianDirectoryURL: vaultManager.obsidianDirectoryURL
            )
            syncthingManager._testSetConflictFiles([workID: [conflict]])
            syncthingManager._testRaise(error: nil, userError: engineError)
        case .vaultInDirectory:
            syncthingManager._testSetFolders([SyncthingManager.FolderInfo(
                id: notesID, label: "Obsidian", path: vaultManager.obsidianDirectoryURL?.path ?? "",
                type: "sendreceive", paused: false, deviceIDs: [serverID, macBookID]
            )])
        case .vaultNoDevices:
            syncthingManager._testSetFolderStatuses([:])
            syncthingManager._testApplyDeviceList([])
        case .deviceStates, .deviceConnecting, .deviceOffline, .devicePaused:
            // Offline is what a device is after the time to reconnect.
            syncthingManager._testApplyDeviceList([])
            syncthingManager.now = { Date(timeIntervalSinceNow: -3_600) }
            syncthingManager._testApplyDeviceList(device(iPadID, "iPad"))
            syncthingManager.now = { Date() }
            syncthingManager._testApplyDeviceList(
                device(serverID, "Home Server", connected: true) + device(macBookID, "MacBook")
                    + device(iPadID, "iPad") + device(studioID, "Studio Computer", paused: true)
            )
        default:
            break
        }
    }

    static let studioID = "N8VKQ4T-5HXDR2W-Y7CMZ6P-J3LBG9S-T4WFQ8K-6RDXN2V-PC7YHM5-Z9KTLQ3"

    private static func device(
        _ id: String, _ name: String, connected: Bool = false, paused: Bool = false
    ) -> [SyncthingManager.DeviceInfo] {
        let json = #"[{"deviceID": "\#(id)", "name": "\#(name)", "connected": \#(connected), "paused": \#(paused)}]"#
        return (try? JSONDecoder().decode([SyncthingManager.DeviceInfo].self, from: Data(json.utf8))) ?? []
    }

    static var listedConflicts: [String: [SyncthingManager.ConflictInfo]] {
        let listed = [conflict, conflictFromThisIPhone, conflictWithUnknownID]
        return switch UserDefaults.standard.string(forKey: "design-preview-conflict") {
        case "none": [:]
        case "long": [notesID: [conflictWithLongName] + listed]
        default: [notesID: listed]
        }
    }

    static let conflictWithLongName = SyncthingManager.ConflictInfo(
        originalPath: "Projects/Research Archive/Reading Notes for the Autumn Term.md",
        conflictPath: "Projects/Research Archive/Reading Notes for the Autumn Term.sync-conflict-20261005-091012-J4QW2ZT.md",
        conflictDate: "20261005-091012",
        deviceShortID: "J4QW2ZT"
    )

    static let longLocalText = """
        # Reading notes

        The first chapter explains why two copies of one note can differ, and what a reader can do about it.

        - [ ] Return the book to the library before the end of the month
        - [ ] Ask Robin for the second volume
        """
    static let longRemoteText = """
        # Reading notes

        The first chapter explains why two copies of one note can differ, and how to compare them line by line.

        - [ ] Return the book to the library before the end of the month
        - [x] Ask Robin for the second volume
        """

    static let engineError = SyncUserError(
        category: .network,
        title: "Connection Issue",
        message: "VaultSync could not reach the server.",
        remediation: "Check your internet connection and try again.",
        technicalDetails: nil
    )

    static let parkedShare = SyncUserError(
        category: .fileAccess,
        title: "Folder Already Contains Files",
        message: "The folder \"Letters\" already contains files. Accepting this share would combine its contents with the shared vault and sync the result to the other devices.",
        remediation: "Tap \"Review and Accept\" to decide, or \"Choose Vault…\" to pick a different location.",
        technicalDetails: nil
    )

    static func share(_ label: String) -> SyncthingManager.PendingFolderInfo {
        SyncthingManager.PendingFolderInfo(
            id: "design-\(label.lowercased())",
            label: label,
            offeredBy: [SyncthingManager.PendingDeviceInfo(deviceID: serverID, name: "Home Server", time: "2026-10-05T09:00:00Z")]
        )
    }

    static func issue(
        _ kind: SyncthingManager.SyncIssueItem.Kind, _ title: String, severity: SyncthingManager.SyncIssueSeverity = .warning
    ) -> SyncthingManager.SyncIssueItem {
        SyncthingManager.SyncIssueItem(
            kind: kind,
            title: title,
            message: "Some shared peers are offline or unreachable right now.",
            remediation: "Reconnect devices or add missing peers to restore continuous sync.",
            severity: severity,
            count: 1,
            folderID: nil,
            deviceID: nil
        )
    }

    /// Long ago, so that the relative times do not count up on the screen.
    static let events: [SyncEventItem] = ([
        (.fileSynced, "File synced", "Daily/2026-10-05.md"),
        (.syncCompleted, "Sync completed", "Notes"),
        (.scanCompleted, "Scan completed", ""),
        (.deviceConnected, "Device connected", "Home Server"),
        (.deviceDisconnected, "Device disconnected", "iPad"),
        (.fileError, "Failed to sync file", "Projects/Research Archive and Reading Notes for the Autumn Term.md"),
    ] as [(SyncEventItem.Kind, String, String)]).enumerated().map { index, event in
        SyncEventItem(
            id: index, kind: event.0, date: Date(timeIntervalSinceNow: -86_400 * 400), title: event.1, detail: event.2,
            folderID: nil, deviceID: nil, filePath: [.fileSynced, .fileError].contains(event.0) ? event.2 : nil
        )
    }
}

/// The views of the home screen that take their state as parameters, in every
/// state at once.
struct DesignPreviewStates: View {
    let screen: DesignPreviewFixture.Screen
    let syncthingManager: SyncthingManager

    var body: some View {
        switch screen {
        case .activity: SyncActivityView(events: DesignPreviewFixture.events)
        case .activityEmpty: SyncActivityView(events: [])
        case .syncIssues: page { issues }
        case .ignoredShares: page { shares([], ignored: ["Old Archive", "Photos"], unreadable: true) }
        default: page { shares(["Letters", "Recipes", "Travel", "Garden"], ignored: []) }
        }
    }

    private func page(@ViewBuilder _ content: () -> some View) -> some View {
        VaultPage(content: content)
            .navigationTitle(Text(verbatim: "States"))
            .navigationBarTitleDisplayMode(.inline)
    }

    /// A share that waits for a decision, one ready to accept, one whose
    /// accept runs, and one whose accept is not confirmed.
    private func shares(_ labels: [String], ignored: [String], unreadable: Bool = false) -> some View {
        PendingSharesView(
            pendingFolders: labels.map(DesignPreviewFixture.share),
            ignoredFolders: ignored.map(DesignPreviewFixture.share),
            failureByFolderID: ["design-letters": DesignPreviewFixture.parkedShare],
            destinationByFolderID: ["design-recipes": .init(text: "Will be saved in “Recipes”.", isCaution: true)],
            inFlightFolderIDs: ["design-travel"],
            awaitingFolderIDs: ["design-garden"],
            obsidianAccessible: true,
            listUnreadable: unreadable,
            filledAction: HomeAction.filled(of: PendingSharesView.acceptActions(for: labels.map(DesignPreviewFixture.share), awaiting: ["design-garden"])),
            onAccept: { _ in }, onRetry: { _ in }, onIgnore: { _ in }, onRestoreIgnored: { _ in },
            onChooseTarget: { _ in }, onReconnectObsidian: {}
        )
    }

    private var issues: some View {
        SyncIssuesView(
            issues: [
                DesignPreviewFixture.issue(.disconnectedPeers, "1 Required Device Is Disconnected"),
                DesignPreviewFixture.issue(.staleSync, "Sync Activity Looks Stale"),
                DesignPreviewFixture.issue(.backgroundSync, "Background Sync Needs Attention", severity: .critical),
            ],
            syncthingManager: syncthingManager,
            onRescanFailedFolders: {}, onOpenAddDevice: {}, onRescanAllVaults: {}, onSelectObsidianFolder: {}
        )
    }
}
#endif
