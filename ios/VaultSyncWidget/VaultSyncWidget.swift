import Foundation
import SwiftUI
import WidgetKit

private enum VaultSyncWidgetConstants {
    static let kind = "VaultSyncWidget"
    static let appGroupSuiteName = "group.eu.vaultsync.shared"
    static let snapshotKey = "vaultsync.widget.snapshot"
    static let syncURL = URL(string: "vaultsync://sync")!
}

private enum VaultSyncWidgetL10n {
    static func tr(_ key: String) -> String {
        NSLocalizedString(key, tableName: nil, bundle: .main, value: key, comment: "")
    }

    static func fmt(_ key: String, _ args: CVarArg...) -> String {
        String(format: tr(key), locale: Locale.current, arguments: args)
    }
}

private struct VaultSyncWidgetSnapshot: Codable, Equatable {
    let lastSyncTime: String
    let lastSyncDuration: Double
    let status: String
    let filesSynced: Int
    let folderCount: Int

    static let empty = VaultSyncWidgetSnapshot(
        lastSyncTime: "",
        lastSyncDuration: 0,
        status: "idle",
        filesSynced: 0,
        folderCount: 0
    )

    var lastSyncDate: Date? {
        guard !lastSyncTime.isEmpty else { return nil }
        return VaultSyncWidgetDateFormatters.parseISO8601(lastSyncTime)
    }

    /// Canonical status decoded from the wire string through the shared registry.
    /// Unknown values resolve to `.attention` — never silently to "all good" —
    /// so the widget can no longer lie when the status model drifts.
    var syncStatus: SyncStatus { SyncStatus.fromWire(status) }

    var statusLabel: String { syncStatus.label }

    var statusSymbol: String { syncStatus.symbolName }

    var statusColor: Color { syncStatus.tint }

    /// The status's color role: the well's wash and glyph color, as in the
    /// app's status hero (#201).
    var statusTone: VaultTone { syncStatus.tone }

    /// The bare glyph for the round well (the `.circle.fill` symbols would
    /// draw a circle in a circle).
    var statusWellSymbol: String { syncStatus.wellSymbolName }

    var lastSyncDescription: String {
        guard let lastSyncDate else { return VaultSyncWidgetL10n.tr("widget_no_sync_yet") }
        return VaultSyncWidgetDateFormatters.relativeDescription(for: lastSyncDate)
    }
}

private enum VaultSyncWidgetDateFormatters {
    static func parseISO8601(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    static func iso8601String(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func relativeDescription(for date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: .now)
    }
}

private struct VaultSyncWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: VaultSyncWidgetSnapshot
}

private struct VaultSyncWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> VaultSyncWidgetEntry {
        VaultSyncWidgetEntry(
            date: .now,
            snapshot: VaultSyncWidgetSnapshot(
                lastSyncTime: VaultSyncWidgetDateFormatters.iso8601String(from: .now.addingTimeInterval(-600)),
                lastSyncDuration: 12,
                status: "idle",
                filesSynced: 24,
                folderCount: 2
            )
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (VaultSyncWidgetEntry) -> Void) {
        completion(VaultSyncWidgetEntry(date: .now, snapshot: loadSnapshot()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<VaultSyncWidgetEntry>) -> Void) {
        let entry = VaultSyncWidgetEntry(date: .now, snapshot: loadSnapshot())
        let refreshDate = Date().addingTimeInterval(15 * 60)
        completion(Timeline(entries: [entry], policy: .after(refreshDate)))
    }

    private func loadSnapshot() -> VaultSyncWidgetSnapshot {
        guard let defaults = UserDefaults(suiteName: VaultSyncWidgetConstants.appGroupSuiteName),
              let json = defaults.string(forKey: VaultSyncWidgetConstants.snapshotKey),
              let data = json.data(using: .utf8),
              let snapshot = try? JSONDecoder().decode(VaultSyncWidgetSnapshot.self, from: data) else {
            return .empty
        }
        return snapshot
    }
}

private struct VaultSyncWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family

    let entry: VaultSyncWidgetEntry

    var body: some View {
        switch family {
        case .systemMedium:
            mediumWidget
        case .accessoryRectangular:
            accessoryWidget
        default:
            smallWidget
        }
    }

    private var smallWidget: some View {
        VStack(alignment: .leading, spacing: 10) {
            statusRow
            VStack(alignment: .leading, spacing: 4) {
                Text(VaultSyncWidgetL10n.tr("widget_last_sync"))
                    .font(.caption2)
                    .foregroundStyle(Color.vaultSecondaryLabel)
                Text(entry.snapshot.lastSyncDescription)
                    .font(.headline)
                    .foregroundStyle(Color.vaultLabel)
                    .lineLimit(1)
                Text(VaultSyncWidgetL10n.fmt("widget_files_synced_format", entry.snapshot.filesSynced))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.vaultLabel)
                // Accent text on the accent wash, the app's tinted-button
                // pair: the brand teal itself is too light for text (#201).
                // One line: a label a little too long for the column
                // shrinks instead of ending in "…" (#360).
                Text(buttonLabel)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(Color.vaultAccentText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.vaultAccentFill, in: Capsule())
            }
            Spacer(minLength: 0)
        }
        .widgetURL(VaultSyncWidgetConstants.syncURL)
        .containerBackground(Color.vaultSurface, for: .widget)
        .accessibilityElement(children: .combine)
    }

    private var mediumWidget: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                statusRow
                metric(label: VaultSyncWidgetL10n.tr("widget_last_sync"), value: entry.snapshot.lastSyncDescription)
                metric(label: VaultSyncWidgetL10n.tr("widget_files_synced"), value: "\(entry.snapshot.filesSynced)")
                metric(label: VaultSyncWidgetL10n.tr("widget_vaults"), value: "\(entry.snapshot.folderCount)")
            }

            Spacer(minLength: 0)

            VStack(alignment: .trailing, spacing: 8) {
                if let lastSyncDate = entry.snapshot.lastSyncDate {
                    Text(lastSyncDate, style: .time)
                        .font(.title3.monospacedDigit())
                        // Without a label VoiceOver reads a bare clock time with
                        // no hint of what it refers to.
                        .accessibilityLabel(VaultSyncWidgetL10n.tr("widget_last_sync"))
                        .accessibilityValue(Text(lastSyncDate, style: .time))
                } else {
                    Text(VaultSyncWidgetL10n.tr("widget_waiting"))
                        .font(.title3.weight(.semibold))
                }

                Text(durationLabel)
                    .font(.caption)
                    .foregroundStyle(Color.vaultSecondaryLabel)
                    .multilineTextAlignment(.trailing)

                // The app's primary button pair: white on the brand teal
                // measured 4.3:1, `vaultOnAccent` on `vaultAccentProminent`
                // clears 4.8:1 (#201). The label takes the first form that
                // fits the column: on one line with its glyph, on one line
                // without, else on two lines. In one form for every label,
                // "Open VaultSync" broke inside a word (#360).
                Link(destination: VaultSyncWidgetConstants.syncURL) {
                    ViewThatFits(in: .horizontal) {
                        Label(buttonLabel, systemImage: "arrow.triangle.2.circlepath")
                            .lineLimit(1)
                        Text(buttonLabel)
                            .lineLimit(1)
                        Text(buttonLabel)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(Color.vaultAccentProminent, in: Capsule())
                    .foregroundStyle(Color.vaultOnAccent)
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(Color.vaultLabel)
            .frame(maxWidth: 120)
        }
        .widgetURL(VaultSyncWidgetConstants.syncURL)
        .containerBackground(Color.vaultSurface, for: .widget)
        .accessibilityElement(children: .combine)
    }

    private var accessoryWidget: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: entry.snapshot.statusSymbol)
                    .foregroundStyle(entry.snapshot.statusColor)
                    .accessibilityHidden(true)
                Text(entry.snapshot.statusLabel)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            Text(entry.snapshot.lastSyncDescription)
                .font(.caption2)
                .lineLimit(1)
            Text(VaultSyncWidgetL10n.fmt("widget_files_tap_to_sync", entry.snapshot.filesSynced))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .widgetURL(VaultSyncWidgetConstants.syncURL)
        .containerBackground(.fill.tertiary, for: .widget)
        .accessibilityElement(children: .combine)
    }

    /// The status in a round well on its own wash, as in the app's status
    /// hero (#201). The label carries the status; the well is decoration.
    private var statusRow: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(entry.snapshot.statusTone.fill)
                Image(systemName: entry.snapshot.statusWellSymbol)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(entry.snapshot.statusTone.tint)
            }
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
            // "Needs Attention" is wider than the small widget's column
            // beside the well: it shrinks a little instead of ending in "…".
            Text(entry.snapshot.statusLabel)
                .font(.headline)
                .foregroundStyle(Color.vaultLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }

    private func metric(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(Color.vaultSecondaryLabel)
            Text(value)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.vaultLabel)
                .lineLimit(1)
        }
    }

    private var buttonLabel: String {
        entry.snapshot.syncStatus == .syncing
            ? VaultSyncWidgetL10n.tr("Open VaultSync")
            : VaultSyncWidgetL10n.tr("widget_sync_now")
    }

    private var durationLabel: String {
        let seconds = Int(entry.snapshot.lastSyncDuration.rounded())
        guard seconds > 0 else { return VaultSyncWidgetL10n.tr("widget_duration_unavailable") }
        return VaultSyncWidgetL10n.fmt("widget_last_run_seconds", seconds)
    }
}

/// The redesign's form of the widget (decision 114): the status as a mark and
/// a word, the last sync and the action.
private struct VaultSyncRedesignedWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    let entry: VaultSyncWidgetEntry

    var body: some View {
        // A widget cannot scroll: a text size too tall for it steps down until
        // every line fits.
        ViewThatFits(in: .vertical) {
            ForEach(Self.textSizes, id: \.self) { size in
                layout.dynamicTypeSize(...size)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(VaultSyncWidgetConstants.syncURL)
        .containerBackground(Color.vaultBackground, for: .widget)
        .accessibilityElement(children: .combine)
    }

    private static let textSizes: [DynamicTypeSize] = [.accessibility5, .xxxLarge, .xxLarge, .xLarge, .large]

    @ViewBuilder private var layout: some View {
        switch family {
        case .systemMedium: mediumWidget
        case .accessoryRectangular: accessoryWidget
        default: smallWidget
        }
    }

    private var smallWidget: some View {
        VStack(alignment: .leading, spacing: 0) {
            statusRow
            Spacer(minLength: VaultSpacing.xs)
            lastSync
            Spacer(minLength: VaultSpacing.xs)
            action.foregroundStyle(Color.vaultAccentText)
        }
    }

    private var mediumWidget: some View {
        VStack(alignment: .leading, spacing: 0) {
            statusRow
            Spacer(minLength: VaultSpacing.xs)
            HStack(alignment: .lastTextBaseline, spacing: VaultSpacing.l) {
                Group {
                    lastSync
                    metric(label: VaultSyncWidgetL10n.tr("widget_vaults"), value: "\(entry.snapshot.folderCount)")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // The button gives way first: the whole widget is its tap target.
            .layoutPriority(1)
            Spacer(minLength: VaultSpacing.xs)
            Link(destination: VaultSyncWidgetConstants.syncURL) {
                action
                    .foregroundStyle(renderingMode == .fullColor ? Color.vaultOnAccent : .primary)
                    .padding(.horizontal, VaultSpacing.m)
                    .padding(.vertical, VaultSpacing.xs)
                    .frame(maxHeight: VaultMetrics.compactButtonHeight)
                    .background(actionFill, in: RoundedRectangle(cornerRadius: VaultRadius.control, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private var accessoryWidget: some View {
        VStack(alignment: .leading, spacing: VaultSpacing.xxs) {
            HStack(spacing: 6) {
                VaultMarkView(entry.snapshot.syncStatus.mark, side: 16, relativeTo: .footnote)
                Text(entry.snapshot.statusLabel)
                    .font(.footnote.weight(.bold))
            }
            Text(lastSyncLine)
                .font(.caption)
            Text(actionLabel)
                .font(.caption)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    /// On one line, else broken before the last word, at the largest text size
    /// where that fits: left to itself, a wide status would end in "…" or
    /// break inside a word (#360).
    private var statusRow: some View {
        let label = entry.snapshot.statusLabel
        var words = label.split(separator: " ")
        let last = words.popLast() ?? ""
        let broken = words.isEmpty ? label : words.joined(separator: " ") + "\n" + last
        return ViewThatFits(in: .horizontal) {
            ForEach(Self.textSizes, id: \.self) { size in
                statusRow(label, lines: 1).dynamicTypeSize(...size)
                statusRow(broken, lines: words.isEmpty ? 1 : 2).dynamicTypeSize(...size)
            }
        }
    }

    private func statusRow(_ text: String, lines: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            // Centered on the first line, as in `StatusLine`.
            VaultMarkView(entry.snapshot.syncStatus.mark, side: 19, relativeTo: .subheadline)
                .foregroundStyle(entry.snapshot.statusColor)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + $0.height / 4 }
            Text(text)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.vaultLabel)
                .lineLimit(lines)
                .minimumScaleFactor(0.6)
        }
    }

    @ViewBuilder private var lastSync: some View {
        if let lastSyncText {
            metric(label: VaultSyncWidgetL10n.tr("widget_last_sync"), value: lastSyncText)
        } else {
            Text(VaultSyncWidgetL10n.tr("widget_no_sync_yet"))
                .font(.footnote)
                .foregroundStyle(Color.vaultSecondaryLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }

    private func metric(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label)
                .font(.footnote)
                .foregroundStyle(Color.vaultSecondaryLabel)
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(Color.vaultLabel)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    private var action: some View {
        Text(actionLabel)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    /// Where the system recolors the widget, only opacity separates the label
    /// from the fill behind it.
    private var actionFill: Color {
        renderingMode == .fullColor ? .vaultAccentProminent : .primary.opacity(0.2)
    }

    private var actionLabel: String {
        entry.snapshot.syncStatus == .syncing
            ? VaultSyncWidgetL10n.tr("Open VaultSync")
            : VaultSyncWidgetL10n.tr("widget_sync_now")
    }

    /// The clock time of a sync from today, and the day of an older one: its
    /// time alone would read as today's.
    private var lastSyncText: String? {
        guard let date = entry.snapshot.lastSyncDate else { return nil }
        let isToday = Calendar.current.isDate(date, inSameDayAs: entry.date)
        let formatter = DateFormatter()
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = isToday ? .none : .short
        formatter.timeStyle = isToday ? .short : .none
        return formatter.string(from: date)
    }

    private var lastSyncLine: String {
        guard let lastSyncText else { return VaultSyncWidgetL10n.tr("widget_no_sync_yet") }
        return "\(VaultSyncWidgetL10n.tr("widget_last_sync")) \(lastSyncText)"
    }
}

private struct VaultSyncWidgetDefinition: Widget {
    let kind = VaultSyncWidgetConstants.kind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: VaultSyncWidgetProvider()) { entry in
            switch DesignRevision.current {
            case .classic: VaultSyncWidgetEntryView(entry: entry)
            case .next: VaultSyncRedesignedWidgetView(entry: entry)
            }
        }
        .configurationDisplayName(VaultSyncWidgetL10n.tr("VaultSync"))
        .description(VaultSyncWidgetL10n.tr("widget_gallery_description"))
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

@main
struct VaultSyncWidgetBundle: WidgetBundle {
    var body: some Widget {
        VaultSyncWidgetDefinition()
    }
}

#Preview(as: .systemSmall) {
    VaultSyncWidgetDefinition()
} timeline: {
    VaultSyncWidgetEntry(
        date: .now,
        snapshot: VaultSyncWidgetSnapshot(
            lastSyncTime: VaultSyncWidgetDateFormatters.iso8601String(from: .now.addingTimeInterval(-420)),
            lastSyncDuration: 8,
            status: "idle",
            filesSynced: 17,
            folderCount: 2
        )
    )
}
