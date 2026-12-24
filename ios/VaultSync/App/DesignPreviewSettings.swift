import CryptoKit
import SwiftUI

#if DEBUG
/// The pages behind the settings, for the design preview. All arguments go
/// with `-design-preview-screen settings`.
extension DesignPreviewFixture {
    /// `-design-preview-settings-page <name>` opens a page over the settings.
    enum SettingsPage: String, Identifiable {
        case filters
        case filtersUnavailable = "filters-unavailable"
        case filtersRecommended = "filters-recommended"
        case diagnostics
        /// The server setup with its manual path closed, and once a wake-up
        /// has arrived.
        case serverSetup = "server-setup"
        case serverDelivering = "server-delivering"

        var id: Self { self }

        static var requested: SettingsPage? {
            guard UIAuditFixture.active == UIAuditFixture.designPreview else { return nil }
            return UserDefaults.standard.string(forKey: "design-preview-settings-page").flatMap(Self.init(rawValue:))
        }
    }

    // MARK: Sync filters

    /// The lines of the filter file, `nil` when it cannot be read, and what
    /// the scan of the vault found.
    static var syncFilters: (patterns: [String]?, detected: [DetectedPattern])? {
        switch SettingsPage.requested {
        case .filters:
            (
                IgnorePreset.recommended.flatMap(\.patterns)
                    + ["*.tmp", "Daily/2026-10-05.md", "Daily/2026-10-05.sync-conflict-*"],
                detectedPatterns
            )
        case .filtersUnavailable: (nil, [])
        case .filtersRecommended: ([], detectedPatterns)
        default: nil
        }
    }

    private static let detectedPatterns = [
        DetectedPattern(pattern: ".git", label: "Git repository", sizeBytes: 12_582_912, fileCount: 480),
        DetectedPattern(pattern: "node_modules", label: "Node modules", sizeBytes: 94_371_840, fileCount: 6214),
    ]

    // MARK: Controlled diagnostics

    /// `-design-preview-pairings <name>,<name>` names the pairings of the
    /// diagnostics page. `lost` alone is a pairing whose app storage is gone.
    enum Pairing: String, CaseIterable {
        case confirm
        case pending
        case paired
        case `operator`
        /// Waits for the operator, and its folder is no longer shared.
        case moved
        case refresh
        case ready
        case checking
        case failed
        case revoked
        case lost

        static var requested: [Pairing] {
            (UserDefaults.standard.string(forKey: "design-preview-pairings") ?? "")
                .split(separator: ",").compactMap { Pairing(rawValue: String($0)) }
        }

        var folderID: String { "design-pairing-\(rawValue)" }

        var state: DiagnosticsPairingRecord.State {
            switch self {
            case .confirm: .acceptanceReceived
            case .pending: .requestPrepared
            case .paired: .active
            case .operator, .moved: .namespaceAwaitingOperator
            case .refresh: .namespaceAuthorizationRefreshRequired
            case .ready, .checking, .failed, .lost: .namespaceActive
            case .revoked: .revoked
            }
        }
    }

    static func capability(of record: DiagnosticsPairingRecord) -> DiagnosticsPairingController.CapabilityState? {
        let pairing = Pairing.requested.first { $0.folderID == record.folderID }
        return pairing == .paired || pairing == .ready ? .available : nil
    }

    static func uploadStatus(of record: DiagnosticsPairingRecord) -> DiagnosticsPairingController.UploadStatus? {
        switch Pairing.requested.first(where: { $0.folderID == record.folderID }) {
        case .ready:
            .init(phase: .roundtripConfirmed, evidence: .init(uploadObserved: true, downloadObserved: true, roundtripConfirmed: true))
        case .checking: .init(phase: .checking, completedPolls: 3)
        case .failed: .init(phase: .conflict)
        default: nil
        }
    }

    /// Reads its pairings from memory and reaches no helper.
    @MainActor static let diagnosticsController: DiagnosticsPairingController? = {
        guard SettingsPage.requested == .diagnostics else { return nil }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("design-preview-diagnostics")
        try? FileManager.default.removeItem(at: directory)
        let store = DiagnosticsCredentialStore(applicationSupportURL: directory, keychain: MemoryKeychain())
        do {
            if Pairing.requested != [.lost] { _ = try store.installationCredential() }
            for pairing in Pairing.requested { try store.save(record(of: pairing)) }
        } catch {
            assertionFailure("the pairings of the design preview: \(error)")
        }
        return DiagnosticsPairingController(
            credentialStore: store, transportFactory: { _, _, _ in throw DiagnosticsProtocolError.unavailable }
        )
    }()

    private static let homeServerID = "P56IOI7-MZJNU2Y-IQGDREY-DM2MGTI-MGL3BXN-PQ6W5BM-TBBZ4TJ-XZWICQ2"

    @MainActor
    static func seedDiagnostics(syncthingManager: SyncthingManager) {
        guard !Pairing.requested.isEmpty else { return }
        let json = #"[{"deviceID":"\#(homeServerID)","name":"Home Server","connected":true}]"#
        syncthingManager._testApplyDeviceList((try? JSONDecoder().decode([SyncthingManager.DeviceInfo].self, from: Data(json.utf8))) ?? [])
        syncthingManager._testSetFolders(Pairing.requested.filter { $0 != .moved }.map {
            SyncthingManager.FolderInfo(
                id: $0.folderID, label: $0 == .confirm ? "Research Archive" : "Notes", path: "/DesignPreview/Notes",
                type: "sendreceive", paused: false, deviceIDs: [homeServerID]
            )
        })
    }

    private static func record(of pairing: Pairing) throws -> DiagnosticsPairingRecord {
        let appKey = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 0x11, count: 32))
        let helperKey = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 0x22, count: 32))
        let appKeyID = DiagnosticsCrypto.keyID(publicKey: appKey.publicKey.rawRepresentation)
        let folderBinding = DiagnosticsCrypto.sha256(Data(pairing.folderID.utf8))
        let digest = Data(repeating: 0x33, count: 32), message = Data([0xa0])
        let isAuthorized = pairing.state == .namespaceActive || pairing.state == .namespaceAuthorizationRefreshRequired
        let waits: Set<DiagnosticsPairingRecord.State> = [.acceptanceReceived, .requestPrepared, .namespaceAwaitingOperator]
        return DiagnosticsPairingRecord(
            id: DiagnosticsPairingRecord.identifier(appKeyID: appKeyID, folderBinding: folderBinding),
            homeserverDeviceID: homeServerID,
            folderID: pairing.folderID,
            endpointHost: "127.0.0.1",
            endpointPort: 443,
            tlsSPKIPin: digest,
            helperPublicKey: helperKey.publicKey.rawRepresentation,
            helperKeyID: DiagnosticsCrypto.keyID(publicKey: helperKey.publicKey.rawRepresentation),
            homeserverBinding: digest,
            folderBinding: folderBinding,
            appSeed: appKey.rawRepresentation,
            appPublicKey: appKey.publicKey.rawRepresentation,
            appKeyID: appKeyID,
            appEpoch: 1,
            helperEpoch: 1,
            currentCredentialStateDigest: digest,
            state: pairing.state,
            hardExpiry: 4_000_000_000,
            localDeadline: waits.contains(pairing.state)
                ? .init(createdWallSeconds: 1, createdContinuousSeconds: 0, expiresContinuousSeconds: 1) : nil,
            lastOutgoing: message,
            lastIncoming: nil,
            transcriptFingerprint: pairing == .confirm ? "7A3F91C2E0B4" : nil,
            namespaceID: isAuthorized ? digest : nil,
            namespaceInitialAppKeyID: isAuthorized ? appKeyID : nil,
            namespaceEnablement: isAuthorized || pairing.state == .namespaceAwaitingOperator ? message : nil,
            namespaceRootDigest: isAuthorized ? digest : nil,
            namespaceManifestDigest: isAuthorized ? digest : nil,
            namespaceManifestEpoch: isAuthorized ? 1 : nil,
            namespaceAuthorizationDigest: isAuthorized ? digest : nil,
            namespaceAuthorizationEpoch: isAuthorized ? 1 : 0,
            pendingLifecycle: nil
        )
    }

    private final class MemoryKeychain: DiagnosticsKeychainAccess {
        private var items: [String: [String: Any]] = [:]

        func copyMatching(_ query: CFDictionary, result: inout AnyObject?) -> OSStatus {
            guard let account = account(in: query) else {
                result = Array(items.values) as NSArray
                return items.isEmpty ? errSecItemNotFound : errSecSuccess
            }
            result = items[account]?[kSecValueData as String] as AnyObject?
            return result == nil ? errSecItemNotFound : errSecSuccess
        }

        func update(_ query: CFDictionary, attributes: CFDictionary) -> OSStatus {
            guard let account = account(in: query), let item = items[account] else { return errSecItemNotFound }
            items[account] = item.merging(attributes as? [String: Any] ?? [:]) { $1 }
            return errSecSuccess
        }

        func add(_ attributes: CFDictionary) -> OSStatus {
            guard let account = account(in: attributes) else { return errSecParam }
            items[account] = attributes as? [String: Any]
            return errSecSuccess
        }

        func delete(_ query: CFDictionary) -> OSStatus {
            guard let account = account(in: query) else {
                items = [:]
                return errSecSuccess
            }
            return items.removeValue(forKey: account) == nil ? errSecItemNotFound : errSecSuccess
        }

        private func account(in query: CFDictionary) -> String? {
            (query as? [String: Any])?[kSecAttrAccount as String] as? String
        }
    }
}

struct DesignPreviewSettingsPages: ViewModifier {
    let syncthingManager: SyncthingManager

    @State private var page: DesignPreviewFixture.SettingsPage?
    @State private var sheet: DesignPreviewFixture.SettingsPage?

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard page == nil, sheet == nil, let requested = DesignPreviewFixture.SettingsPage.requested else { return }
                if requested == .diagnostics {
                    DesignPreviewFixture.seedDiagnostics(syncthingManager: syncthingManager)
                }
                if requested == .filtersRecommended { sheet = requested } else { page = requested }
            }
            .navigationDestination(item: $page) { page in
                switch page {
                case .filters, .filtersUnavailable, .filtersRecommended:
                    IgnorePatternsView(folderID: DesignPreviewFixture.notesID, syncthingManager: syncthingManager)
                case .diagnostics:
                    ControlledDiagnosticsView(syncthingManager: syncthingManager)
                case .serverSetup, .serverDelivering:
                    RelayServerSetupView(isDelivering: page == .serverDelivering)
                }
            }
            .sheet(item: $sheet) { _ in
                SyncFilterRecommendationSheet(folderID: DesignPreviewFixture.notesID, syncthingManager: syncthingManager)
            }
    }
}
#endif
