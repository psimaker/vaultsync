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
}

struct DesignPreviewSettingsPages: ViewModifier {
    let syncthingManager: SyncthingManager

    @State private var page: DesignPreviewFixture.SettingsPage?
    @State private var sheet: DesignPreviewFixture.SettingsPage?

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard page == nil, sheet == nil, let requested = DesignPreviewFixture.SettingsPage.requested else { return }
                if requested == .filtersRecommended { sheet = requested } else { page = requested }
            }
            .navigationDestination(item: $page) { page in
                switch page {
                case .filters, .filtersUnavailable, .filtersRecommended:
                    IgnorePatternsView(folderID: DesignPreviewFixture.notesID, syncthingManager: syncthingManager)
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
