import SwiftUI

#if DEBUG
/// The first run's other states and its sheets, for the design preview. Both
/// arguments go with `-design-preview-screen onboarding`.
extension DesignPreviewFixture {
    /// `-design-preview-onboarding start|offers|done`: before the Obsidian
    /// folder is connected, two offered shares with an error, or every step
    /// done. An offer needs a decision when its ID is in
    /// `-syncthing.userRemovedFolderIDs '(design-journal)'`.
    @MainActor
    static func seedOnboarding(syncthingManager: SyncthingManager, vaultManager: VaultManager) {
        let state = UserDefaults.standard.string(forKey: "design-preview-onboarding")
        switch state {
        case "start", "offers":
            if state == "start" {
                vaultManager._testSetAccess(accessible: false, detectedVaults: [], obsidianDirectoryURL: nil)
            } else {
                syncthingManager._testRaise(error: nil, userError: SyncUserError(
                    category: .syncthingNotRunning, title: "Could Not Start Sync",
                    message: "The sync engine did not start.", remediation: "Restart VaultSync.", technicalDetails: nil
                ))
            }
            syncthingManager._testSetPendingFolders([("design-recipes", "Recipes"), ("design-journal", "Journal")].map {
                SyncthingManager.PendingFolderInfo(id: $0.0, label: $0.1, offeredBy: [])
            })
        case "done":
            syncthingManager._testSetFolders([
                SyncthingManager.FolderInfo(
                    id: notesID, label: "Notes", path: "/DesignPreview/Notes", type: "sendreceive",
                    paused: false, deviceIDs: [serverID]
                ),
            ])
        default:
            break
        }
    }

    /// `-design-preview-setup-sheet <name>` opens a sheet over the onboarding.
    enum SetupSheet: String, Identifiable {
        case addDevice = "add-device"
        case checklist
        case shareTarget = "share-target"
        case shareTargetEmpty = "share-target-empty"
        case hubSeveral = "hub-several"
        case hubNone = "hub-none"
        case hubSearchFailed = "hub-search-failed"
        /// The address of a scanned link did not answer.
        case hubLink = "hub-link"

        var id: Self { self }

        static var requested: SetupSheet? {
            UserDefaults.standard.string(forKey: "design-preview-setup-sheet").flatMap(Self.init(rawValue:))
        }
    }

    @MainActor
    static func hubPairingModel(for sheet: SetupSheet, syncthingManager: SyncthingManager) -> HubPairingModel {
        guard sheet == .hubLink else {
            let model = hubPairingModel(syncthingManager: syncthingManager)
            let discovery: HubPairingModel.Discovery = switch sheet {
            case .hubNone: .noneFound
            case .hubSearchFailed: .failed(.noNetwork)
            default: .found([
                HubCandidate(address: "192.168.1.20:8390", name: "VaultSync Hub"),
                HubCandidate(address: "192.168.1.31:8390", name: "Studio"),
            ])
            }
            model._previewSet(fields: model.fields, discovery: discovery, hello: nil, selectedVaultID: nil, provisioned: nil, path: [])
            return model
        }
        let unreachable = HubPairingFailure(kind: .unreachable, message: "")
        let model = HubPairingModel(environment: HubPairingModel.Environment(
            begin: { "design-preview" },
            end: { _ in },
            normalizeCode: { SyncBridgeService.hubPairingNormalizeCode($0) },
            discover: { _ in .failure(unreachable) },
            handshake: { _, _, _ in .failure(unreachable) },
            provision: { _, _, _ in .failure(unreachable) },
            register: { _, _ in .failure(unreachable) },
            engineRunning: { true },
            localFolderIDs: { [] },
            deviceName: { "iPhone" }
        ))
        model._previewSet(
            fields: HubCodeFields(first: "TULIP", second: "ANCHOR", number: "42"),
            discovery: .fromLink("192.168.1.20:8390"), hello: nil, selectedVaultID: nil, provisioned: nil, path: []
        )
        model.pair()
        return model
    }
}

struct DesignPreviewSetupSheets: ViewModifier {
    let syncthingManager: SyncthingManager
    let vaultManager: VaultManager
    let subscriptionManager: SubscriptionManager
    let shareAccept: ShareAcceptCoordinator

    @State private var sheet: DesignPreviewFixture.SetupSheet?

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard UIAuditFixture.active == UIAuditFixture.designPreview else { return }
                sheet = DesignPreviewFixture.SetupSheet.requested
            }
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .addDevice:
                    AddDeviceSheet(syncthingManager: syncthingManager, onError: { _ in })
                case .checklist:
                    SetupChecklistSheet(
                        syncthingManager: syncthingManager, vaultManager: vaultManager,
                        subscriptionManager: subscriptionManager, onAction: { _ in }
                    )
                case .shareTarget, .shareTargetEmpty:
                    ShareTargetPickerView(
                        shareLabel: "Recipes", defaultName: "Recipes",
                        eligibleVaults: sheet == .shareTarget ? ["Archive", "Cooking"] : [],
                        // The answer "Link Share" gets, so that the error can be shown.
                        onConfirm: { "The folder “\($0)” already contains files. Choose an empty vault or a new name." }
                    )
                case .hubSeveral, .hubNone, .hubSearchFailed, .hubLink:
                    AddHubSheet(
                        syncthingManager: syncthingManager, vaultManager: vaultManager, shareAccept: shareAccept,
                        model: DesignPreviewFixture.hubPairingModel(for: sheet, syncthingManager: syncthingManager)
                    )
                }
            }
    }
}
#endif
