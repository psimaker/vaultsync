import SwiftUI

#if DEBUG
/// `.vaultCard(tone:radius:)` and `VaultCardGroup`, plain and in every tone.
struct CardSamples: View {
    var body: some View {
        GalleryCaption("Card: plain, then every tone")
        card("Plain")
            .vaultCard()
        ForEach(VaultTone.galleryCases, id: \.self) { tone in
            card(tone.galleryName)
                .vaultCard(tone: tone)
        }
        GalleryCaption("Card: button and hero radius")
        card("Button radius")
            .vaultCard(radius: VaultRadius.button)
        card("Hero radius")
            .vaultCard(radius: VaultRadius.hero)
        GalleryCaption("Group: plain, then every tone")
        VaultCardGroup {
            VaultRow("Notes")
            VaultRow("Work")
            VaultRow("Recipes")
        }
        ForEach(VaultTone.galleryCases, id: \.self) { tone in
            VaultCardGroup(tone: tone) {
                VaultRow(tone.galleryName, systemImage: "folder", iconTint: tone.tint) {
                    VaultChevron()
                }
                VaultRow("Notes", subtitle: "1,284 notes")
            }
        }
    }

    private func card(_ title: String) -> some View {
        Text(title)
            .font(.body)
            .foregroundStyle(Color.vaultLabel)
            .padding(VaultSpacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// `VaultRow` with each leading and trailing part, alone and combined, and
/// the `.vaultRow` button style.
struct RowSamples: View {
    var body: some View {
        GalleryCaption("Leading part and subtitle")
        VaultCardGroup {
            VaultRow("Title only")
            VaultRow("Subtitle", subtitle: "Synced 2 minutes ago")
            VaultRow("Icon", systemImage: "folder")
            VaultRow("Muted icon", systemImage: "laptopcomputer", iconTint: .vaultSecondaryLabel)
            VaultRow("Icon and subtitle", subtitle: "Synced 2 minutes ago", systemImage: "folder")
            VaultRow("Monospaced subtitle", subtitle: DesignPreviewFixture.serverID, systemImage: "server.rack", monospacedSubtitle: true)
            VaultRow("Busy", subtitle: "Connecting…", systemImage: "laptopcomputer", busy: true)
        }
        GalleryCaption("Trailing part")
        VaultCardGroup {
            VaultRow("Value") {
                value("310 notes")
            }
            VaultRow("Chevron") {
                VaultChevron()
            }
            VaultRow("Value and chevron", systemImage: "folder") {
                value("310 notes")
                VaultChevron()
            }
            VaultRow("Status dot and chevron", subtitle: "Connected", systemImage: "laptopcomputer", iconTint: .vaultSecondaryLabel) {
                StatusDot(status: .synced)
                VaultChevron()
            }
            VaultRow("Spinner", systemImage: "heart") {
                ProgressView()
                    .controlSize(.small)
            }
        }
        GalleryCaption("Long texts")
        VaultCardGroup {
            VaultRow(GalleryText.longTitle, subtitle: GalleryText.longMessage, systemImage: "folder") {
                value("310 notes")
                VaultChevron()
            }
        }
        GalleryCaption("Value parameter: short, long, with a chevron, in a button")
        VaultCardGroup {
            VaultRow("Value", value: "310 notes")
            VaultRow("Long value", value: "Up to date since this morning at 9:41", systemImage: "folder")
            VaultRow("Value and chevron", subtitle: "Synced 2 minutes ago", value: "310 notes", systemImage: "folder") {
                VaultChevron()
            }
            valueButton
            valueButton
                .disabled(true)
        }
        GalleryCaption("Row button: enabled, disabled")
        VaultCardGroup {
            Button {} label: {
                VaultRow("Sync Filters", systemImage: "line.3.horizontal.decrease.circle") {
                    VaultChevron()
                }
            }
            .buttonStyle(.vaultRow)
            Button {} label: {
                VaultRow("Rescan Vault", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.vaultRow)
            .disabled(true)
        }
    }

    private var valueButton: some View {
        Button {} label: {
            VaultRow("Devices", value: "3 connected", systemImage: "laptopcomputer") {
                VaultChevron()
            }
        }
        .buttonStyle(.vaultRow)
    }

    /// A row's value as the settings draw it.
    private func value(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Color.vaultSecondaryLabel)
    }
}

/// `VaultList`, which applies `vaultListRows` and `vaultListBackground`.
struct ListSamples: View {
    /// A list has no height of its own inside a scrolling page, so it takes
    /// that of its content.
    @State private var height: CGFloat = 420

    var body: some View {
        VaultList {
            SwiftUI.Section {
                Text(verbatim: "Text row")
                Label {
                    Text(verbatim: "Label row")
                } icon: {
                    Image(systemName: "folder")
                }
                Text(GalleryText.longMessage)
                ExternalLinkButton(titleKey: "Read the guide", url: DocURL.serverSetupGuide)
            } header: {
                Text(verbatim: "Section header")
            } footer: {
                Text(verbatim: "Section footer")
            }
        }
        .onScrollGeometryChange(for: CGFloat.self, of: \.contentSize.height) { _, contentHeight in
            height = max(contentHeight, 1)
        }
        .scrollDisabled(true)
        .frame(height: height)
    }
}
#endif
