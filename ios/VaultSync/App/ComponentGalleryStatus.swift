import SwiftUI

#if DEBUG
/// `StatusDot` and `StatusChip` for every status, for no status, and in every
/// tone.
struct StatusSamples: View {
    var body: some View {
        GalleryCaption("Dot: every status, then none")
        VaultCardGroup {
            ForEach(SyncStatus.allCases, id: \.self) { status in
                VaultRow(status.label) {
                    StatusDot(status: status)
                }
            }
            VaultRow("No status") {
                StatusDot(status: nil)
            }
        }
        GalleryCaption("Chip: every status, then none")
        VaultFlowLayout {
            ForEach(SyncStatus.allCases, id: \.self) { status in
                StatusChip(text: status.label, tone: status.tone, systemImage: status.symbolName)
            }
            StatusChip(text: "No status")
        }
        GalleryCaption("Chip: every tone, without a symbol")
        VaultFlowLayout {
            ForEach(VaultTone.galleryCases, id: \.self) { tone in
                StatusChip(text: tone.galleryName, tone: tone)
            }
        }
        GalleryCaption("Chip: long text")
        StatusChip(text: GalleryText.longTitle, tone: .accent, systemImage: "folder")
        GalleryCaption("Chip: on a wash")
        ForEach([VaultTone.info, .attention], id: \.self) { tone in
            VStack(alignment: .leading, spacing: VaultSpacing.xs) {
                StatusChip(text: tone.galleryName, tone: tone)
                StatusChip(text: "2 vaults", systemImage: "folder")
            }
            .padding(VaultSpacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .vaultCard(tone: tone)
        }
    }
}

/// `StatusHeroCard` for every status and option, and `VaultHeroHeader` in
/// every tone. The symbol pulses only while syncing.
struct HeroSamples: View {
    var body: some View {
        GalleryCaption("Hero card: every status")
        ForEach(SyncStatus.allCases, id: \.self) { status in
            StatusHeroCard(status: status, title: status.label, subtitle: "Last sync 2 minutes ago") {
                StatusChip(text: "2 vaults", systemImage: "folder")
                StatusChip(text: "Background Sync active", tone: .accent, systemImage: "antenna.radiowaves.left.and.right")
            }
        }
        GalleryCaption("Hero card: title only, busy, own symbol, disclosure")
        StatusHeroCard(status: .synced, title: "Title only")
        StatusHeroCard(status: .starting, title: "Busy", subtitle: "Connecting to MacBook", busy: true)
        StatusHeroCard(status: .synced, title: "Own symbol", subtitle: "Not a sync status", systemImage: "antenna.radiowaves.left.and.right")
        Button {} label: {
            StatusHeroCard(status: .attention, title: "Disclosure", subtitle: "The whole card is a button", showsDisclosure: true)
        }
        .buttonStyle(.plain)
        GalleryCaption("Hero card: long texts")
        StatusHeroCard(status: .attention, title: GalleryText.longTitle, subtitle: GalleryText.longMessage, showsDisclosure: true) {
            StatusChip(text: "12 vaults", systemImage: "folder")
            StatusChip(text: "3 of 5 devices connected", systemImage: "laptopcomputer")
        }
        GalleryCaption("Hero header: every tone, pulsing, busy")
        ForEach(VaultTone.galleryCases, id: \.self) { tone in
            header(VaultHeroHeader(tone: tone, systemImage: "checkmark", title: tone.galleryName, subtitle: "Home Server"))
        }
        header(VaultHeroHeader(tone: .accent, systemImage: "arrow.triangle.2.circlepath", title: "Pulsing", pulses: true))
        header(VaultHeroHeader(tone: .accent, systemImage: "arrow.down", title: "Busy", busy: true))
    }

    private func header(_ header: VaultHeroHeader) -> some View {
        header
            .padding(VaultSpacing.gutter)
            .vaultCard(radius: VaultRadius.hero)
    }
}

/// `ActionCard` for every status, and with each optional part.
struct ActionCardSamples: View {
    var body: some View {
        ForEach(SyncStatus.allCases, id: \.self) { status in
            ActionCard(
                status: status,
                title: status.label,
                message: "“Work” was last checked 2 minutes ago.",
                actionTitle: "Review",
                action: {}
            )
        }
        GalleryCaption("Title only, title and message, second action")
        ActionCard(status: .attention, title: "Title only")
        ActionCard(status: .error, title: "Title and message", message: "The folder of “Work” is missing.")
        ActionCard(
            status: .attention,
            title: "Second action",
            message: "The folder of “Work” is missing.",
            actionTitle: "Choose Folder",
            action: {},
            secondary: {
                AnyView(ExternalLinkButton(titleKey: "Read the guide", url: DocURL.serverSetupGuide))
            }
        )
        GalleryCaption("Long texts")
        ActionCard(
            status: .attention,
            title: GalleryText.longTitle,
            message: GalleryText.longMessage,
            actionTitle: "Compare the Two Versions of Each Note",
            action: {}
        )
    }
}

/// `VaultNotice` in every tone.
struct NoticeSamples: View {
    var body: some View {
        ForEach(VaultTone.galleryCases, id: \.self) { tone in
            VaultNotice(systemImage: "info.circle", text: tone.galleryName, tone: tone)
        }
        GalleryCaption("Long text")
        VaultNotice(systemImage: "folder", text: GalleryText.longMessage)
    }
}

/// `VaultEmptyState` with each optional part.
struct EmptyStateSamples: View {
    var body: some View {
        VaultEmptyState(systemImage: "folder", title: "No Vaults")
        VaultEmptyState(systemImage: "laptopcomputer", title: "No Devices", message: "Add the computer that holds your notes.")
        VaultEmptyState(systemImage: "checkmark.circle", title: GalleryText.longTitle, message: GalleryText.longMessage) {
            VaultButtonRow {
                Button("Add Device") {}
                    .buttonStyle(.vault(.primary, compact: true))
                Button("Scan Code") {}
                    .buttonStyle(.vault(.neutral, compact: true))
            }
        }
    }
}

/// `VaultSectionHeader`, `MonoField`, `ExactText` and `StatusTag`. A field
/// shows its copied state for 1.5 seconds after a tap.
struct TextSamples: View {
    var body: some View {
        GalleryCaption("Section header: short, long")
        VaultSectionHeader("Vaults")
        VaultSectionHeader(GalleryText.longTitle)
        GalleryCaption("Monospaced field: a device ID, a text over three lines")
        MonoField(text: DesignPreviewFixture.serverID, accessibilityName: "Device ID")
        MonoField(text: ".obsidian/workspace.json .obsidian/workspace-mobile.json .obsidian/cache .obsidian/plugins/*/data.json .trash (?d).DS_Store (?d)Thumbs.db *.tmp ~$*")
        GalleryCaption("Name shown letter by letter: a path, an address")
        ExactText("Projects/Website relaunch/Meeting notes/2026-10-05.md")
        ExactText("192.168.1.20:8390")
        GalleryCaption("Tag: short, long")
        StatusTag(text: "Recommended")
        StatusTag(text: "Recommended for vaults that are shared between several computers")
    }
}

/// `VaultFlowLayout`: items that wrap, one wider than the line, and links with
/// a wider spacing.
struct LayoutSamples: View {
    var body: some View {
        GalleryCaption("Flow layout: chips")
        VaultFlowLayout {
            ForEach(["Notes", "Work", "Recipes", "Reading List", "Projects", "Daily"], id: \.self) { name in
                StatusChip(text: name, systemImage: "folder")
            }
            StatusChip(text: GalleryText.longTitle, systemImage: "folder")
        }
        GalleryCaption("Flow layout: links, 16 pt apart")
        VaultFlowLayout(spacing: VaultSpacing.l) {
            ForEach(["Connect Folder", "Choose Vault", "Skip This Step"], id: \.self) { title in
                Button(title) {}
                    .buttonStyle(.vaultLink)
            }
        }
    }
}
#endif
