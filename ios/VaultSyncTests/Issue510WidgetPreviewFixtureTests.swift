import Foundation
import Testing
@testable import VaultSync

#if DEBUG && targetEnvironment(simulator)

/// The widget-preview fixture writes the snapshot its launch arguments name,
/// so the Home Screen widget can be pictured in every state (#510). These
/// tests read the arguments from a defaults suite of their own, never from
/// the app group.
@Suite("The widget-preview fixture writes the snapshot its arguments name (#510)")
struct Issue510WidgetPreviewFixtureTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func defaults(_ values: [String: String]) -> UserDefaults {
        let name = "issue510-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        for (key, value) in values { defaults.set(value, forKey: key) }
        return defaults
    }

    @Test("Without a status there is no snapshot, so nothing is written")
    func noStatusNoSnapshot() {
        #expect(WidgetPreviewFixture.snapshot(from: defaults([:]), now: now) == nil)
        #expect(WidgetPreviewFixture.snapshot(from: defaults(["widget-preview-status": ""]), now: now) == nil)
    }

    @Test("A status alone takes the defaults: seven minutes ago, eight seconds, 24 files, two vaults")
    func statusAloneTakesTheDefaults() {
        let snapshot = WidgetPreviewFixture.snapshot(
            from: defaults(["widget-preview-status": "attention"]), now: now
        )
        #expect(snapshot == WidgetSnapshotStore.Snapshot(
            lastSyncTime: WidgetSnapshotStore.iso8601String(from: now.addingTimeInterval(-7 * 60)),
            lastSyncDuration: 8,
            status: "attention",
            filesSynced: 24,
            folderCount: 2
        ))
    }

    @Test("Every argument reaches the snapshot as given")
    func everyArgumentReachesTheSnapshot() {
        let snapshot = WidgetPreviewFixture.snapshot(
            from: defaults([
                "widget-preview-status": "syncing",
                "widget-preview-last-sync": "90",
                "widget-preview-duration": "0",
                "widget-preview-files": "12345",
                "widget-preview-vaults": "17",
            ]),
            now: now
        )
        #expect(snapshot == WidgetSnapshotStore.Snapshot(
            lastSyncTime: WidgetSnapshotStore.iso8601String(from: now.addingTimeInterval(-90 * 60)),
            lastSyncDuration: 0,
            status: "syncing",
            filesSynced: 12345,
            folderCount: 17
        ))
    }

    @Test("A widget that never synced gets no time of a last sync")
    func neverSyncedHasNoTime() {
        let snapshot = WidgetPreviewFixture.snapshot(
            from: defaults(["widget-preview-status": "starting", "widget-preview-last-sync": "never"]),
            now: now
        )
        #expect(snapshot?.lastSyncTime == "")
        #expect(snapshot?.status == "starting")
    }

    @Test("The status is written as given, so an unknown one shows what the widget makes of it")
    func statusIsWrittenAsGiven() {
        let snapshot = WidgetPreviewFixture.snapshot(
            from: defaults(["widget-preview-status": "something-new"]), now: now
        )
        #expect(snapshot?.status == "something-new")
        #expect(SyncStatus.fromWire(snapshot?.status ?? "") == .attention)
    }

    @Test("Outside the widget-preview fixture nothing is written")
    func nothingOutsideTheFixture() {
        // The unit-test host runs without `-uiaudit-fixture`: the app group
        // keeps what it holds.
        #expect(UIAuditFixture.active != UIAuditFixture.widgetPreview)
        let before = WidgetSnapshotStore.read()
        WidgetPreviewFixture.applyIfRequested()
        #expect(WidgetSnapshotStore.read() == before)
    }
}
#endif
