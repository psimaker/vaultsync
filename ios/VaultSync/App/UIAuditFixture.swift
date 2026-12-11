import Foundation

#if DEBUG
/// LAB: launch-argument fixtures for verifying safety-relevant UI empirically
/// on a simulator — consent dialogs and error rows that otherwise need a
/// paired peer or damaged on-disk state (#64/#65 audit evidence). Pass
/// `-uiaudit-fixture <name>` plus `-hasCompletedOnboarding YES` at launch to
/// seed the state. While a fixture is active the app skips all engine
/// management: the seeded folder/status state must not be overwritten by live
/// bridge polling (same reasoning as TestHost). Compiled out of release
/// builds, so it can never affect shipping behaviour.
enum UIAuditFixture {
    static let mergeConsent = "merge-consent"
    /// The merge question for a target in an earlier copy (#308).
    static let mergeConsentEarlierCopy = "merge-consent-earlier-copy"
    /// The merge question whose yes finds the share placed in another folder
    /// (#552), so the alert after the yes shows without an engine.
    static let mergeConsentChanged = "merge-consent-changed"
    static let removalConsent = "removal-consent"
    static let markerError = "marker-error"
    static let deviceRemovalConsent = "device-removal-consent"
    static let conflictResolveConsent = "conflict-resolve-consent"
    /// Representative fictional state for redesign screenshots (#187) —
    /// see `DesignPreviewFixture`.
    static let designPreview = "design-preview"
    /// Writes a widget snapshot named by its own arguments, for the widget's
    /// pictures on a simulator (#510) — see `WidgetPreviewFixture`.
    static let widgetPreview = "widget-preview"

    /// The fixture named by `-uiaudit-fixture <name>`, read via the argument
    /// domain UserDefaults overlay; nil in any normal run.
    static var active: String? {
        UserDefaults.standard.string(forKey: "uiaudit-fixture")
    }

    static var isActive: Bool { active != nil }

    /// The accept a fixture answers with in place of the engine's (#552).
    @MainActor
    static func shareAcceptEnvironment(
        _ live: ShareAcceptCoordinator.Environment
    ) -> ShareAcceptCoordinator.Environment {
        guard active == mergeConsentChanged else { return live }
        var environment = live
        environment.settled = { true }
        environment.offersUnreadable = { false }
        environment.accept = { _, _ in .placementChanged(targetName: "Life Notes (2)", holdsFiles: false) }
        return environment
    }
}
#endif
