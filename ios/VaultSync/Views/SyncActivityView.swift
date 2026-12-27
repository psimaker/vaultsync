import SwiftUI

struct SyncActivityView: View {
    let events: [SyncEventItem]

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            switch DesignRevision.current {
            case .classic: classic
            case .next: next
            }
        }
        .navigationTitle("Sync Activity")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var next: some View {
        VaultPage {
            if events.isEmpty {
                VaultEmptyState(
                    systemImage: "clock.arrow.circlepath",
                    title: L10n.tr("No Activity Yet"),
                    message: L10n.tr("Recent scan, sync, connection, and error events will appear here.")
                )
            } else {
                VaultCardGroup {
                    ForEach(events, content: row)
                }
            }
        }
    }

    /// By hand and not a `VaultRow`: the time keeps counting, which only a
    /// text of its own can do.
    private func row(_ event: SyncEventItem) -> some View {
        GlyphBesideText {
            glyph(event)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: VaultSpacing.xs) {
                Text(event.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color.vaultLabel)
                Group {
                    if !event.detail.isEmpty {
                        ExactText(event.detail, isExact: Self.showsPath(event))
                    }
                    Text(event.date, style: .relative)
                }
                .font(.subheadline)
                .foregroundStyle(Color.vaultSecondaryLabel)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }

    /// Of a file that failed the detail is a sentence with the path in it.
    nonisolated static func showsPath(_ event: SyncEventItem) -> Bool {
        event.detail == event.filePath
    }

    /// Beside the texts all glyphs share a column; above them each starts at
    /// the page's margin.
    @ViewBuilder
    private func glyph(_ event: SyncEventItem) -> some View {
        let symbol = Image(systemName: event.symbolName.symbolName(in: .next))
            .font(.title3)
            .foregroundStyle(event.isError ? Color.statusError : Color.vaultSecondaryLabel)
        if dynamicTypeSize.isAccessibilitySize {
            symbol
        } else {
            symbol.vaultLeadingSlot()
        }
    }

    private var classic: some View {
        VaultList {
            if events.isEmpty {
                ContentUnavailableView(
                    L10n.tr("No Activity Yet"),
                    systemImage: "clock.arrow.circlepath",
                    description: Text(L10n.tr("Recent scan, sync, connection, and error events will appear here."))
                )
            } else {
                ForEach(events) { event in
                    HStack(alignment: .top, spacing: VaultSpacing.m) {
                        Image(systemName: event.symbolName)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(event.isError ? Color.statusError : Color.statusInfo)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(event.title)
                                .font(.subheadline.weight(.semibold))
                            if !event.detail.isEmpty {
                                Text(event.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text(event.date, style: .relative)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, VaultSpacing.xxs)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
