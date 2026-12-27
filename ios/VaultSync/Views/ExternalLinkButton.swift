import SwiftUI

/// Static URLs used in multiple UI surfaces. Centralizing them removes
/// force-unwrapped string literals from view code.
enum DocURL {
    static let privacyPolicy = URL(string: "https://github.com/psimaker/vaultsync/blob/main/PRIVACY.md")!
    static let termsOfUse = URL(string: "https://github.com/psimaker/vaultsync/blob/main/TERMS.md")!
    static let syncthingIgnoring = URL(string: "https://docs.syncthing.net/users/ignoring.html")!
    static let serverSetupGuide = URL(string: "https://github.com/psimaker/vaultsync/blob/main/notify/README.md")!
    /// Desktop-side steps for offering a folder to this iPhone — the one
    /// onboarding step that happens on another machine (#69).
    static let desktopShareHelp = URL(string: "https://github.com/psimaker/vaultsync/blob/main/docs/troubleshooting.md#no-pending-shares-appear")!
}

/// A link-styled button that opens a URL externally without inheriting the
/// row-wide tap behavior of a sibling `NavigationLink`. Use instead of `Link`
/// inside `List`/`Form` rows that also contain navigation or action controls.
struct ExternalLinkButton: View {
    /// An English key of `Localizable.strings`.
    let titleKey: String
    let url: URL

    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            openURL(url)
        } label: {
            HStack(spacing: 3) {
                title
                Image(systemName: "arrow.up.right")
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
            // Accent TEXT token, not the tint: the brand teal is short of
            // 4.5:1 for text, and these links sit on tinted cards (#187).
            .foregroundStyle(Color.vaultAccentText)
            // The 44pt minimum touch target lives in the label, so every
            // help link gets it at any font size (#187 review).
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
    }

    /// A button centers the lines of its label. In the redesign the link
    /// stands at the margin, so a long title that wraps starts there too.
    @ViewBuilder
    private var title: some View {
        switch DesignRevision.current {
        case .classic: Text(L10n.tr(titleKey))
        case .next: Text(L10n.tr(titleKey)).multilineTextAlignment(.leading)
        }
    }
}
