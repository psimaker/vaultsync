import SwiftUI

#if DEBUG
/// `.vault(_:compact:busy:)` in every kind and state, and `VaultButtonRow`.
/// A pressed button shows only while it is held.
struct ButtonSamples: View {
    var body: some View {
        ForEach(VaultButtonStyle.Kind.galleryCases, id: \.self) { kind in
            GalleryCaption(kind.galleryName)
            ForEach(SampleButton.State.allCases, id: \.self) { state in
                SampleButton(kind: kind, state: state)
            }
            GalleryCaption("\(kind.galleryName), compact")
            VaultButtonRow {
                SampleButton(kind: kind, state: .enabled, compact: true)
                SampleButton(kind: kind, state: .disabled, compact: true)
            }
            SampleButton(kind: kind, state: .busy, compact: true)
        }
        GalleryCaption("Long labels")
        SampleButton(kind: .primary, state: .enabled, title: "Sync “\(GalleryText.longTitle)”")
        VaultButtonRow {
            SampleButton(kind: .primary, state: .enabled, compact: true, title: "Reconnect Obsidian Folder")
            SampleButton(kind: .neutral, state: .enabled, compact: true, title: "Choose Another Vault")
        }
        GalleryCaption("Three in a row")
        VaultButtonRow {
            SampleButton(kind: .primary, state: .enabled, compact: true, title: "Keep")
            SampleButton(kind: .tinted, state: .enabled, compact: true, title: "Skip")
            SampleButton(kind: .neutral, state: .enabled, compact: true, title: "Later")
        }
    }
}

private struct SampleButton: View {
    enum State: String, CaseIterable {
        case enabled = "Enabled"
        case disabled = "Disabled"
        case busy = "Busy"
    }

    let kind: VaultButtonStyle.Kind
    let state: State
    var compact = false
    var title: String?

    var body: some View {
        Button {} label: {
            HStack(spacing: VaultSpacing.s) {
                if state == .busy {
                    ProgressView()
                        .tint(kind.gallerySpinnerTint)
                        .accessibilityHidden(true)
                }
                Text(title ?? state.rawValue)
            }
        }
        .buttonStyle(.vault(kind, compact: compact, busy: state == .busy))
        // The style leaves disabling a busy button to its caller.
        .disabled(state != .enabled)
    }
}

private extension VaultButtonStyle.Kind {
    static let galleryCases: [Self] = [.primary, .tinted, .neutral, .destructive]

    var galleryName: String {
        switch self {
        case .primary: "Primary"
        case .tinted: "Tinted"
        case .neutral: "Neutral"
        case .destructive: "Destructive"
        }
    }

    /// The color of the kind's label.
    var gallerySpinnerTint: Color {
        switch self {
        case .primary: .vaultOnAccent
        case .tinted: .vaultAccentText
        case .neutral: .vaultLabel
        case .destructive: .statusErrorText
        }
    }
}

/// `.vaultLink` and `ExternalLinkButton`, on the page and on a tinted card.
struct LinkSamples: View {
    var body: some View {
        GalleryCaption("Link button: enabled, disabled, long")
        linkButton("Review")
        linkButton("Review, disabled")
            .disabled(true)
        linkButton("Show the notes that changed on more than one device")
        GalleryCaption("External link: short, long, on a tinted card")
        ExternalLinkButton(titleKey: "Read the guide", url: DocURL.serverSetupGuide)
        ExternalLinkButton(titleKey: "Read how to set up a server with Docker Compose or a prebuilt binary", url: DocURL.serverSetupGuide)
        ExternalLinkButton(titleKey: "Read the guide", url: DocURL.serverSetupGuide)
            .padding(.horizontal, VaultSpacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .vaultCard(tone: .attention)
    }

    private func linkButton(_ title: String) -> some View {
        Button(title) {}
            .buttonStyle(.vaultLink)
    }
}
#endif
