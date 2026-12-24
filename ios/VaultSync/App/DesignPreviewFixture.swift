import Foundation

#if DEBUG
/// LAB: the design-preview fixture (#187). `-uiaudit-fixture design-preview`
/// seeds a representative, entirely fictional state — two vaults, three
/// devices, and per screen a conflict or a pending share — so every
/// redesigned screen can be captured on a simulator in light and dark without
/// a paired peer. `-design-preview-screen <name>` picks the screen.
///
/// Like every UI-audit fixture it runs with engine management disabled (see
/// `UIAuditFixture`): nothing here starts the engine or touches a bookmark.
/// Paths never settle, so the automatic share-accept pass stays parked
/// (decision 008) — except on the screens of a vault's card (`earlier-copy`,
/// `overlapping-vault`, `vault-gone-others-sync`), which settle them as the
/// reconcile at launch would, because a card offers another folder only on
/// settled paths (#310). Those screens seed no pending share, so the pass
/// has nothing to accept. The settled reconcile reads the Obsidian
/// visibility findings again, which may record what it found in the
/// standard defaults; with the fixture's two vaults directly in the
/// selected folder it finds nothing. Compiled out of release builds.
enum DesignPreviewFixture {
    enum Screen: String {
        /// Everything synced — the calm home screen.
        case home
        /// A conflict and a pending share waiting on the user.
        case attention
        /// An install connected to a folder that is not Obsidian's own
        /// (#270): the notice with its way out, and a pending share that
        /// says where it would arrive.
        case outsideObsidian = "outside-obsidian"
        /// A vault whose folder is gone, with a copy of it found under the
        /// selected folder (#315): the card that says so and names the way
        /// on.
        case earlierCopy = "earlier-copy"
        /// A vault whose folder is gone, with its own folder found where
        /// another vault syncs it (#330): the card that says so and names
        /// the way on.
        case overlappingVault = "overlapping-vault"
        /// The page of a vault whose folder is gone (#378): its "Folder
        /// Path Missing" card, with the engine's path of the folder in the
        /// status as on a device, and the Location row under it.
        case vaultFolderMissing = "vault-folder-missing"
        /// A vault with another folder in its own place, which may be a copy
        /// put there (#329): its card under Sync Issues, with no rescan
        /// offered. The `-page` screen opens the vault's page, where the
        /// card carries its title.
        case copyInPlace = "copy-in-place"
        case copyInPlacePage = "copy-in-place-page"
        /// A vault whose folder could not be checked because a read failed
        /// (#329): its card under Sync Issues, and on the vault's page.
        case folderUnchecked = "folder-unchecked"
        case folderUncheckedPage = "folder-unchecked-page"
        /// A vault whose folder is gone while another vault still syncs in
        /// the selected folder (#310): its card says why it offers no other
        /// folder, and names the ways on.
        case vaultGoneOthersSync = "vault-gone-others-sync"
        /// Two vaults syncing into one folder, both paused by the check at
        /// launch (#45): the card under Sync Issues and its steps (#598).
        case sharedFolder = "shared-folder"
        /// A vault whose folder lies inside another vault's folder, both
        /// paused by the check at launch (#45): the card under Sync Issues
        /// and its steps (#598).
        case nestedVault = "nested-vault"
        /// One vault mid-transfer.
        case syncing
        case devices
        case device
        case vault
        case conflicts
        case conflict
        case relay
        /// Set Up Your Server with its manual path open (#588), shown over
        /// the Plus tab.
        case serverSetup = "server-setup"
        case settings
        /// First run: Obsidian connected, no device yet.
        case onboarding
        /// First run: Obsidian connected and a device added — the share
        /// from the computer is the next step.
        case onboardingShare = "onboarding-share"
        /// The Add Hub sheet (#174) over a first pairing — no device, no
        /// vault yet. `-design-preview-add-hub-step code|code-found|code-keyboard|scan|vault|done`
        /// picks the step (default: code, the search still running;
        /// code-keyboard focuses the number field to show the number pad;
        /// scan opens the QR scanner over the code step, in the camera state
        /// `xcrun simctl privacy` gives the app — granted shows the camera
        /// unavailable on a simulator, revoked shows the way to Settings).
        case addHub = "add-hub"
        /// Every shared component in each of its variants and states, over
        /// the home screen.
        case components
        /// Obsidian not connected yet, and a pending share.
        case noAccess = "no-access"
        /// An error of Syncthing's, conflicts in a vault that syncs, and a
        /// vault nobody shares.
        case trouble
        /// Every state of a pending share, of the ignored ones and of a
        /// notice under Sync Issues, over the home screen.
        case pendingShares = "pending-shares"
        case ignoredShares = "ignored-shares"
        case syncIssues = "sync-issues"
        case activity
        case activityEmpty = "activity-empty"
        /// The page of a vault synced as part of the whole Obsidian directory,
        /// and one without a status and without a device.
        case vaultInDirectory = "vault-in-directory"
        case vaultNoDevices = "vault-no-devices"
        /// The devices list with a device in every state, and the pages of
        /// those that are not connected.
        case deviceStates = "device-states"
        case deviceConnecting = "device-connecting"
        case deviceOffline = "device-offline"
        case devicePaused = "device-paused"
    }

    /// The Add Hub step a design-preview run shows. Besides the steps named
    /// at `Screen.addHub`, three hold a step while the Hub is asked, with the
    /// busy button (#354): code-pairing (Pair), vault-asking (Sync) and
    /// reconnect-asking (Reconnect, every vault already on this iPhone).
    static var addHubStep: String {
        UserDefaults.standard.string(forKey: "design-preview-add-hub-step") ?? "code"
    }

    /// The code step with the number field focused: the number pad and the
    /// Done above it.
    static var addHubShowsKeyboard: Bool {
        addHubStep == "code-keyboard"
    }

    /// The code step with the QR scanner open over it (#353).
    static var addHubShowsScanner: Bool {
        addHubStep == "scan"
    }

    /// `-design-preview-components-section <name>` opens the component
    /// gallery at that section; the names are `ComponentGallery.Section`'s.
    static var componentsSection: ComponentGallery.Section? {
        UserDefaults.standard.string(forKey: "design-preview-components-section")
            .flatMap(ComponentGallery.Section.init(rawValue:))
    }

    /// `-design-preview-line-diff YES` opens the resolve screen with the
    /// line-by-line comparison switched on.
    static var showsLineDiff: Bool {
        UserDefaults.standard.bool(forKey: "design-preview-line-diff")
    }

    static var screen: Screen {
        UserDefaults.standard.string(forKey: "design-preview-screen")
            .flatMap(Screen.init(rawValue:)) ?? .home
    }

    static let notesID = "design-notes"
    static let workID = "design-work"
    static let serverID = "P7DHKQX-2LZC4VN-YB5TQ3M-W6KR2JD-HS4NFXA-9UEQ7CL-MVZ3TBW-K2RX8QA"
    static let macBookID = "J4QW2ZT-8NDKX3R-LC7VYHP-5MQB2TS-W9FRK4D-ZX6GTN2-QH3LPV8-B7YMC5E"
    static let iPadID = "T2MXH7R-WQ4ZLK9-D3NPC6V-8YBGJ5S-K7FRX2Q-HM9VTD4-ZC6LQW3-P5NJB8R"
    /// An app's own folder, in the form the folder picker hands out
    /// Obsidian's (#270) — under a path of another shape every pending
    /// share would say that Obsidian cannot show it.
    private static let obsidianRoot = "/DesignPreview/Containers/Data/Application/5B2E0C4A-9D17-4E6B-A3F1-7C8D2E4F6A1B/Documents"
    /// A folder the user made under "On My iPhone" and named "Obsidian".
    private static let selfMadeRoot = "/DesignPreview/Containers/Shared/AppGroup/0F3C5A7E-2B4D-4C6E-8A1F-9E7D5C3B1A20/File Provider Storage/Obsidian"

    private static var root: String {
        screen == .outsideObsidian ? selfMadeRoot : obsidianRoot
    }

    /// Named after the MacBook's short ID, the first group of its device ID.
    static let conflict = SyncthingManager.ConflictInfo(
        originalPath: "Daily/2026-10-05.md",
        conflictPath: "Daily/2026-10-05.sync-conflict-20261005-091012-J4QW2ZT.md",
        conflictDate: "20261005-091012",
        deviceShortID: "J4QW2ZT"
    )
    /// Named after this iPhone, as the bridge reports it (#544).
    static let conflictFromThisIPhone = SyncthingManager.ConflictInfo(
        originalPath: "Projects/Roadmap.md",
        conflictPath: "Projects/Roadmap.sync-conflict-20261004-184502-K7QM2XD.md",
        conflictDate: "20261004-184502",
        deviceShortID: "K7QM2XD",
        thisDevice: true
    )
    /// Named after an ID no paired device has (#544).
    static let conflictWithUnknownID = SyncthingManager.ConflictInfo(
        originalPath: "Reading List.md",
        conflictPath: "Reading List.sync-conflict-20261003-071530-RV6WDLN.md",
        conflictDate: "20261003-071530",
        deviceShortID: "RV6WDLN"
    )

    /// `-design-preview-conflict this-iphone|id|long` opens the resolve screen
    /// on the copy named after this iPhone, after an unknown ID, or on one
    /// with a long name, which then also leads the list; by default on the one
    /// named after the MacBook. `none` leaves the list without a conflict; the
    /// resolve screen, opened directly, then still shows the MacBook's.
    static var openedConflict: SyncthingManager.ConflictInfo {
        switch UserDefaults.standard.string(forKey: "design-preview-conflict") {
        case "this-iphone": conflictFromThisIPhone
        case "id": conflictWithUnknownID
        case "long": conflictWithLongName
        default: conflict
        }
    }

    /// `-design-preview-conflict-note missing|missing-large` opens the resolve
    /// screen on a copy whose note no longer exists (#604): with the copy's
    /// text, or with the copy over the read bound. `too-large|failed|loading`
    /// opens it without a comparison, `long-text` with long lines.
    static var conflictPage: ConflictPage {
        switch UserDefaults.standard.string(forKey: "design-preview-conflict-note") {
        case "missing": .noteMissing(copy: conflictRemoteText)
        case "missing-large": .noteMissingCopyTooLarge(bytes: 3_400_000)
        case "too-large": .tooLarge(bytes: 3_400_000)
        case "failed": .from(note: .failed("open Daily/2026-10-05.md: permission denied"), copy: .content(conflictRemoteText))
        case "loading": .loading
        case "long-text": .comparison(note: longLocalText, copy: longRemoteText)
        default: .comparison(note: conflictLocalText, copy: conflictRemoteText)
        }
    }

    /// `-design-preview-conflict-confirm restore|delete` opens the resolve
    /// screen with that choice's confirmation shown (#604).
    static var conflictConfirmation: ConflictLabels.Choice? {
        switch UserDefaults.standard.string(forKey: "design-preview-conflict-confirm") {
        case "restore": .restoreNote
        case "delete": .deleteCopy
        default: nil
        }
    }

    /// Note bodies the conflict screen shows instead of a bridge read.
    static let conflictLocalText = """
        # Monday

        - [x] Call the bank
        - [ ] Draft the Hub post
        - [ ] Water the plants
        """
    static let conflictRemoteText = """
        # Monday

        - [ ] Call the bank
        - [x] Draft the Hub post
        - [ ] Water the plants
        - [ ] Buy coffee
        """

    @MainActor
    static func seed(syncthingManager: SyncthingManager, vaultManager: VaultManager) {
        let screen = self.screen
        let firstRun = screen == .onboarding || screen == .onboardingShare || screen == .addHub
        vaultManager._testSetAccess(
            accessible: true,
            detectedVaults: firstRun ? [] : ["Notes", "Work"],
            obsidianDirectoryURL: URL(fileURLWithPath: root, isDirectory: true)
        )
        syncthingManager._testSetRunning(true)
        syncthingManager._testSetLastBackgroundSyncOutcome(nil)
        guard !firstRun else {
            syncthingManager._testSetFolders([])
            syncthingManager._testApplyDeviceList(screen == .onboardingShare ? devices : [])
            return
        }

        switch screen {
        case .sharedFolder:
            syncthingManager._testSetFolders([
                folder(id: notesID, label: "Notes", deviceIDs: [serverID, macBookID], paused: true),
                folder(id: workID, label: "Work", deviceIDs: [serverID], path: "\(root)/Notes", paused: true),
            ])
        case .nestedVault:
            syncthingManager._testSetFolders([
                folder(id: notesID, label: "Notes", deviceIDs: [serverID, macBookID], paused: true),
                folder(id: workID, label: "Work", deviceIDs: [serverID], path: "\(root)/Notes/Work", paused: true),
            ])
        default:
            syncthingManager._testSetFolders([
                folder(id: notesID, label: "Notes", deviceIDs: [serverID, macBookID]),
                folder(id: workID, label: "Work", deviceIDs: [serverID]),
            ])
        }
        let workStatus: SyncthingManager.FolderStatusInfo
        switch screen {
        case .syncing, .trouble:
            workStatus = status(state: "syncing", pct: 63, files: 307, bytes: 9_437_184, need: 3)
        case .earlierCopy, .overlappingVault, .vaultGoneOthersSync:
            workStatus = status(state: "error", pct: 100, files: 310, bytes: 9_437_184, need: 0, errorReason: "folder_path_missing")
        case .vaultFolderMissing:
            workStatus = status(
                state: "error", pct: 100, files: 310, bytes: 9_437_184, need: 0,
                errorReason: "folder_path_missing",
                errorMessage: "folder path missing",
                errorPath: "\(root)/Work"
            )
        case .copyInPlace, .copyInPlacePage:
            // The bridge's reason and text for it (decision 084).
            workStatus = status(
                state: "error", pct: 100, files: 310, bytes: 9_437_184, need: 0,
                errorReason: "folder_not_its_directory",
                errorMessage: "folder directory is not the directory this folder synced in",
                errorPath: "\(root)/Work"
            )
        case .folderUnchecked, .folderUncheckedPage:
            workStatus = status(
                state: "error", pct: 100, files: 310, bytes: 9_437_184, need: 0,
                errorReason: "folder_directory_unchecked",
                errorMessage: "folder directory could not be checked: read the file number of the marker's directory",
                errorPath: "\(root)/Work"
            )
        default:
            workStatus = status(state: "idle", pct: 100, files: 310, bytes: 9_437_184, need: 0)
        }
        syncthingManager._testSetFolderStatuses([
            notesID: status(state: "idle", pct: 100, files: 1284, bytes: 44_040_192, need: 0),
            workID: workStatus,
        ])
        let cardScreens: Set<Screen> = [.earlierCopy, .overlappingVault, .vaultGoneOthersSync]
        if cardScreens.contains(screen) {
            // A card offers another folder only on settled paths, by what
            // syncs in the selected folder (#310): the reconcile the app
            // runs at launch, with nothing found — what it found is set
            // below.
            syncthingManager._testSetLastReconcileObsidianRoot(root)
            // The rule looks at the disk for each vault's directory; the
            // fixture's paths are not on it. Notes is there, Work is gone.
            syncthingManager.directoryLook = { path in
                path.hasSuffix("/Notes") ? .there : .notThere
            }
            syncthingManager._testFinishReconcile(
                syncthingManager._testBeginReconcile(),
                finding: FolderPathReconciler.Outcome()
            )
        }
        if screen == .outsideObsidian {
            // The notice judges by the vaults set up in the selected folder
            // (#310); on paths that never settle that cannot be told, so the
            // preview gives the answer a device would: Notes and Work.
            syncthingManager._previewSelectedFolderVaults = .known([notesID, workID].sorted())
        }
        if screen == .vaultGoneOthersSync {
            FolderPathReconciler._previewSetRel([workID: "Work", notesID: "Notes"])
        }
        if screen == .earlierCopy {
            // Only a vault with a known place under the selected folder is
            // ever looked for there, so the card comes with its mapping.
            FolderPathReconciler._previewSetRel([workID: "Work"])
            syncthingManager._testSetFoldersWithoutTheirStorage([workID])
        }
        if screen == .vaultFolderMissing {
            FolderPathReconciler._previewSetRel([workID: "Work"])
        }
        if screen == .overlappingVault {
            FolderPathReconciler._previewSetRel([workID: "Work"])
            syncthingManager._testSetFoldersOverlappingAnotherFolder([workID])
        }
        syncthingManager._testApplyDeviceList(devices)
        let now = Date()
        syncthingManager._testSetLastSyncTimes(
            global: now.addingTimeInterval(-120),
            byFolder: [notesID: now.addingTimeInterval(-120), workID: now.addingTimeInterval(-3_600)]
        )
        switch screen {
        case .attention, .vault:
            syncthingManager._testSetConflictFiles([notesID: [conflict]])
        case .conflicts, .conflict:
            syncthingManager._testSetConflictFiles(listedConflicts)
        default:
            syncthingManager._testSetConflictFiles([:])
        }
        // The real classification over the seeded state, without the disk
        // and without what an earlier run chose to keep.
        syncthingManager._testSetObsidianVisibilityFindings(ObsidianVisibility.findings(
            selectedRoot: root,
            folders: syncthingManager.folders.map { (id: $0.id, path: $0.path) },
            env: ObsidianVisibility.Environment(
                canonicalize: { $0 },
                content: { _ in nil },
                record: { [] }
            )
        ))
        syncthingManager._testSetPendingFolders(screen == .attention || screen == .outsideObsidian ? [
            SyncthingManager.PendingFolderInfo(
                id: "design-recipes",
                label: "Recipes",
                offeredBy: [
                    SyncthingManager.PendingDeviceInfo(
                        deviceID: serverID,
                        name: "Home Server",
                        time: "2026-10-05T09:00:00Z"
                    ),
                ]
            ),
        ] : [])
        seedHomeState(of: screen, syncthingManager: syncthingManager, vaultManager: vaultManager)
    }

    /// The Add Hub flow at the requested step, without a network: a Hub
    /// that answered the search, the canvas's code and catalog.
    @MainActor
    static func hubPairingModel(syncthingManager: SyncthingManager) -> HubPairingModel {
        let notes = HubVault(id: "vs-4f2a91c07b3e", label: "Notes", files: 1_284, devices: 2)
        let work = HubVault(id: "vs-9c1d22aa0e57", label: "Work", files: 310, devices: 1)
        let hello = HubHello(hubName: "VaultSync Hub", hubDeviceID: serverID, catalogAvailable: true, vaults: [notes, work])
        let model = HubPairingModel(environment: HubPairingModel.Environment(
            begin: { "design-preview" },
            end: { _ in },
            normalizeCode: { SyncBridgeService.hubPairingNormalizeCode($0) },
            discover: { _ in .success([HubCandidate(address: "192.168.1.20:8390", name: "VaultSync Hub")]) },
            handshake: { _, _, _ in .success(hello) },
            provision: { _, _, _ in .success(notes) },
            register: { _, _ in .success(()) },
            engineRunning: { true },
            localFolderIDs: { addHubStep == "reconnect-asking" ? [notes.id, work.id] : [] },
            deviceName: { "iPhone" }
        ))
        let fields = HubCodeFields(first: "TULIP", second: "ANCHOR", number: "42")
        let found = HubPairingModel.Discovery.found([HubCandidate(address: "192.168.1.20:8390", name: "VaultSync Hub")])
        switch addHubStep {
        case "code-pairing":
            model._previewSet(fields: fields, discovery: found, hello: nil, selectedVaultID: nil, provisioned: nil, path: [], working: true)
        case "vault-asking":
            model._previewSet(fields: fields, discovery: found, hello: hello, selectedVaultID: notes.id, provisioned: nil, path: [.vault], working: true)
        case "reconnect-asking":
            model._previewSet(fields: fields, discovery: found, hello: hello, selectedVaultID: nil, provisioned: nil, path: [.vault], working: true)
        case "vault":
            model._previewSet(fields: fields, discovery: found, hello: hello, selectedVaultID: notes.id, provisioned: nil, path: [.vault])
        case "done":
            model._previewSet(fields: fields, discovery: found, hello: hello, selectedVaultID: notes.id, provisioned: notes, path: [.vault, .done])
        case "code-found", "code-keyboard":
            model._previewSet(fields: fields, discovery: found, hello: nil, selectedVaultID: nil, provisioned: nil, path: [])
        default:
            // The canvas's moment: the code typed, the search still running.
            model._previewSet(fields: fields, discovery: .searching, hello: nil, selectedVaultID: nil, provisioned: nil, path: [])
        }
        return model
    }

    private static func folder(
        id: String,
        label: String,
        deviceIDs: [String],
        path: String? = nil,
        paused: Bool = false
    ) -> SyncthingManager.FolderInfo {
        SyncthingManager.FolderInfo(
            id: id,
            label: label,
            path: path ?? "\(root)/\(label)",
            type: "sendreceive",
            paused: paused,
            deviceIDs: deviceIDs
        )
    }

    private static func status(
        state: String,
        pct: Double,
        files: Int,
        bytes: Int64,
        need: Int,
        errorReason: String? = nil,
        errorMessage: String? = nil,
        errorPath: String? = nil
    ) -> SyncthingManager.FolderStatusInfo {
        SyncthingManager.FolderStatusInfo(payload: .init(
            state: state,
            stateChanged: "2026-10-05T09:12:00Z",
            completionPct: pct,
            globalBytes: bytes,
            globalFiles: files + need,
            localBytes: bytes,
            localFiles: files,
            needBytes: Int64(need) * 4_096,
            needFiles: need,
            inProgressBytes: 0,
            errorReason: errorReason,
            errorMessage: errorMessage,
            errorPath: errorPath,
            errorChanged: nil
        ))
    }

    /// `DeviceInfo` decodes only — the same construction path the other
    /// UI-audit fixtures use. The iPad is offline and shares no vault, so it
    /// raises no "required device" issue.
    private static var devices: [SyncthingManager.DeviceInfo] {
        let json = """
            [
              {"deviceID": "\(serverID)", "name": "Home Server", "connected": true, "paused": false},
              {"deviceID": "\(macBookID)", "name": "MacBook", "connected": true, "paused": false},
              {"deviceID": "\(iPadID)", "name": "iPad", "connected": false, "paused": false}
            ]
            """
        return (try? JSONDecoder().decode([SyncthingManager.DeviceInfo].self, from: Data(json.utf8))) ?? []
    }
}
#endif
