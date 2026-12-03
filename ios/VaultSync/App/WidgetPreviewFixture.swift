import Foundation

#if DEBUG && targetEnvironment(simulator)
/// LAB: writes the widget snapshot a launch argument names, so the Home Screen
/// widget can be looked at in every state on a simulator (#510). The widget
/// takes a new snapshot only when the app asks for a new timeline, which
/// `WidgetSnapshotStore.write` does.
///
/// Launch with `-uiaudit-fixture widget-preview -widget-preview-status <wire>`
/// (`synced`, `syncing`, `starting`, `attention`, `error`, `paused`). The
/// fixture keeps the app from managing the engine (`UIAuditFixture`), so no
/// live status overwrites the snapshot. Optional:
/// `-widget-preview-last-sync <minutes ago | never>` (default 7),
/// `-widget-preview-duration <seconds>` (default 8),
/// `-widget-preview-files <count>` (default 24),
/// `-widget-preview-vaults <count>` (default 2).
/// `ios/scripts/widget-shots/widget-shots.sh` drives it.
///
/// Compiled into Debug builds for the simulator only: no Release build and no
/// build for a device carries it, so the widget's shared data on a phone is
/// written by the app's own sync state alone.
enum WidgetPreviewFixture {
    static let statusKey = "widget-preview-status"
    static let lastSyncKey = "widget-preview-last-sync"
    static let durationKey = "widget-preview-duration"
    static let filesKey = "widget-preview-files"
    static let vaultsKey = "widget-preview-vaults"

    /// Writes the named snapshot when the widget-preview fixture is active;
    /// does nothing in any other run.
    static func applyIfRequested() {
        guard UIAuditFixture.active == UIAuditFixture.widgetPreview,
              let snapshot = snapshot(from: .standard, now: Date()) else { return }
        WidgetSnapshotStore.write(snapshot: snapshot)
    }

    /// The snapshot the arguments describe, or nil without a status.
    static func snapshot(from defaults: UserDefaults, now: Date) -> WidgetSnapshotStore.Snapshot? {
        guard let status = defaults.string(forKey: statusKey), !status.isEmpty else { return nil }
        let lastSync: String
        switch defaults.string(forKey: lastSyncKey) {
        case "never":
            lastSync = ""
        case let minutes?:
            lastSync = WidgetSnapshotStore.iso8601String(
                from: now.addingTimeInterval(-60 * Double(Int(minutes) ?? 7))
            )
        case nil:
            lastSync = WidgetSnapshotStore.iso8601String(from: now.addingTimeInterval(-7 * 60))
        }
        return WidgetSnapshotStore.Snapshot(
            lastSyncTime: lastSync,
            lastSyncDuration: Double(integer(defaults, durationKey) ?? 8),
            status: status,
            filesSynced: integer(defaults, filesKey) ?? 24,
            folderCount: integer(defaults, vaultsKey) ?? 2
        )
    }

    private static func integer(_ defaults: UserDefaults, _ key: String) -> Int? {
        guard let value = defaults.string(forKey: key) else { return nil }
        return Int(value)
    }
}
#endif
