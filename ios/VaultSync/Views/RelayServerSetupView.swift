import SwiftUI
import UIKit

/// Guides the user through the one mandatory server-side step for Cloud Relay:
/// running the `vaultsync-notify` helper on their homeserver. Cloud Relay does
/// nothing until this helper is sending wake-ups, so this screen is surfaced
/// right after purchase and from the Cloud Relay settings section.
struct RelayServerSetupView: View {
    /// Whether the relay has already delivered a wake-up to this device. When
    /// true the helper is confirmed running and we show a success banner.
    var isDelivering: Bool = false

    @State private var installerCopied = false
    @State private var previewCopied = false
    @State private var doctorCopied = false
    @State private var manualSetupExpanded = Self.opensManualSetup
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The primary setup path: a one-line installer that finds config.xml on the
    /// server, runs the helper as the uid:gid owning it (the #1 setup failure),
    /// and picks Docker or a prebuilt-binary service automatically. Nothing in
    /// it is user-specific — identity comes from the server's own Syncthing at
    /// runtime — so it is a stable constant, short enough to type by hand when
    /// copy-paste can't reach the server shell. Internal, not private, so the
    /// regression test can pin it.
    static let installerCommand = "curl -fsSL https://vaultsync.eu/notify.sh | sh"

    /// The manual path names no helper image, which an installed build could
    /// not keep current: the installer's preview prints the image or release,
    /// the user, and every step for this server (decision 105).
    static let previewCommand = installerCommand + " -s -- --dry-run"

    /// Escalation path (#91) for "installer ran, but no wake-up ever arrived":
    /// the helper's built-in self-check. Shown as the Docker-flavor command (the
    /// installer's primary choice, on the container its Docker path creates);
    /// systemd/launchd installs are covered by the section footer (re-run the
    /// installer — it ends with the same check) and the troubleshooting link.
    /// Internal, not private, so the regression test can pin it.
    static let doctorCommand = "docker exec vaultsync-notify vaultsync-notify --doctor"

    var body: some View {
        VaultList {
            if isDelivering {
                Section {
                    VaultListStatus(
                        text: L10n.tr("Your server helper is running — wake-ups are being delivered."),
                        systemImage: "checkmark.seal.fill",
                        tone: .success,
                        releasedFont: .subheadline
                    )
                }
            }

            Section {
                Text(L10n.tr("Background Sync needs a small helper on your server. It watches Syncthing for changes and sends VaultSync a wake-up signal — it never sees your notes. Without it, the subscription has nothing to wake the app with."))
                    .font(DesignRevision.current == .classic ? .subheadline : .body)
                    .vaultListLabel()
            } header: {
                VaultListHeader(L10n.tr("Why this step"))
            }

            Section {
                Self.commandBox(Self.installerCommand, accessibilityLabelKey: "Installer command")
                copyButton(for: Self.installerCommand, copied: $installerCopied)
                    .vaultListButton(Self.installerButton(isDelivering: isDelivering))
            } header: {
                VaultListHeader(L10n.tr("One step — run this on your server"))
            } footer: {
                Text(L10n.tr("That’s the whole setup — nothing to edit, no API key to copy. The installer finds your Syncthing config, sets the right permissions, and starts the helper. The helper then wakes this iPhone once on its own, and VaultSync flips to “Background Sync active” as soon as that first wake-up arrives. Keep it running on a machine that stays on (server or NAS)."))
                    .vaultListNote()
            }

            // The manual path stays collapsed by default: the one-liner above is
            // the whole setup for most users.
            Section {
                DisclosureGroup(isExpanded: $manualSetupExpanded) {
                    Text(L10n.tr("To see first what the installer would do, run this preview. It changes nothing and prints every step for your server, including where it found your Syncthing config, the user the helper runs as, and the helper version it installs."))
                        .vaultListNote(released: .footnote)
                    Self.commandBox(Self.previewCommand, accessibilityLabelKey: "Preview command")
                    copyButton(for: Self.previewCommand, copied: $previewCopied)
                        .vaultListButton()
                    Text(L10n.tr("To run the helper yourself, follow the setup guide. Its docker run command uses the current helper version and runs it as the user that owns config.xml."))
                        .vaultListNote(released: .footnote)
                    ExternalLinkButton(titleKey: "Full setup guide (Docker Compose, prebuilt binaries, NAS notes)", url: DocURL.serverSetupGuide)
                        .font(DesignRevision.current == .classic ? .subheadline : .body)
                } label: {
                    switch DesignRevision.current {
                    case .classic:
                        Label(L10n.tr("Manual & advanced setup"), systemImage: "wrench.and.screwdriver")
                    case .next:
                        let title = Text(L10n.tr("Manual & advanced setup"))
                            .font(.body.weight(.medium))
                            .vaultListLabel()
                        if SetupRowGlyph.isShown(in: .next, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize) {
                            Label { title } icon: { Image(systemName: "wrench.and.screwdriver") }
                        } else {
                            title
                        }
                    }
                }
            } footer: {
                Text(L10n.tr("Prefer Docker Compose, a NAS package, or a plain binary? The full guide covers them all."))
                    .vaultListNote()
            }

            // Escalation path (#91): the installer footer above only tells the
            // success story. Users who ran it and saw nothing flip in the app
            // previously had no next step anywhere in the app. Hidden once
            // delivery is confirmed — the self-check is noise then.
            if !isDelivering {
                Section {
                    Text(L10n.tr("On your server, run the helper’s built-in self-check. It tests every link in the chain — config, Syncthing access, relay connection, wake-up trigger — and prints exactly which step fails:"))
                        .vaultListNote(released: .footnote)
                    Self.commandBox(Self.doctorCommand, accessibilityLabelKey: "Self-check command")
                    copyButton(for: Self.doctorCommand, copied: $doctorCopied)
                        .vaultListButton()
                    if let url = SyncUserError.troubleshootingURL(anchor: "relay-quick-triage") {
                        ExternalLinkButton(titleKey: "Open full relay troubleshooting", url: url)
                            .font(DesignRevision.current == .classic ? .subheadline : .body)
                    }
                } header: {
                    VaultListHeader(L10n.tr("Already ran it and nothing happened?"))
                } footer: {
                    Text(L10n.tr("Installed without Docker, or not sure which flavor you have? Just run the installer again — it is safe to repeat and finishes with the same self-check. The troubleshooting guide has the exact --doctor command for every install flavor.").keepingOptionsWhole())
                        .vaultListNote()
                }
            }
        }
        .navigationTitle(L10n.tr("Set Up Your Server"))
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Collapsed in every real run; the design preview opens it (#588).
    private static var opensManualSetup: Bool {
        #if DEBUG
        UIAuditFixture.active == UIAuditFixture.designPreview && DesignPreviewFixture.screen == .serverSetup
        #else
        false
        #endif
    }

    static func commandBox(
        _ command: String, accessibilityLabelKey: String, in revision: DesignRevision = .current
    ) -> some View {
        let label = L10n.tr(accessibilityLabelKey)
        let text = Text(command)
            .font(.vaultMono(.caption))
            .vaultListLabel()
            .textSelection(.enabled)
            .padding(VaultSpacing.m)
        return Group {
            switch revision {
            case .classic:
                ScrollView(.horizontal, showsIndicators: true) { text }
            case .next:
                // Wrapped, so that no part of the command is hidden.
                text
                    .unhyphenated()
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .modifier(CommandGround())
        .accessibilityLabel(revision == .next ? Text(spoken: label) : Text(label))
        .accessibilityValue(revision == .next ? Text(spoken: command) : Text(command))
    }

    /// The redesign fills one button: copying the command, until the helper
    /// it installs is known to run.
    nonisolated static func installerButton(isDelivering: Bool) -> VaultButtonStyle.Kind {
        isDelivering ? .neutral : .primary
    }

    private func copyButton(for command: String, copied: Binding<Bool>) -> some View {
        Button {
            UIPasteboard.general.string = command
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            copied.wrappedValue = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied.wrappedValue = false
            }
        } label: {
            Label(
                copied.wrappedValue ? L10n.tr("Copied") : L10n.tr("Copy Command"),
                systemImage: copied.wrappedValue ? "checkmark.circle" : "doc.on.doc"
            )
        }
    }
}

/// What a command lies on: a gray panel, or the frame of the redesign.
private struct CommandGround: ViewModifier {
    func body(content: Content) -> some View {
        switch DesignRevision.current {
        case .classic:
            content.background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: VaultRadius.control, style: .continuous))
        case .next:
            content.vaultFieldFrame(isActive: false)
                .listRowSeparator(.hidden)
        }
    }
}
