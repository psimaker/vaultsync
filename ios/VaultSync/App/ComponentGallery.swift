import SwiftUI

#if DEBUG
/// Every component of `Views/DesignSystem.swift` and `Views/StatusMarks.swift`,
/// and `ExternalLinkButton`, in each variant and state its API offers, so a
/// change to one is visible on a single screen. Opened by
/// `-design-preview-screen components`.
struct ComponentGallery: View {
    /// The raw values are the names the launch argument takes; see
    /// `DesignPreviewFixture.componentsSection`.
    enum Section: String, CaseIterable {
        case buttons
        case links
        case cards
        case rows
        case status
        case marks
        case heroes
        case actionCards = "action-cards"
        case notices
        case noticeBlocks = "notice-blocks"
        case emptyStates = "empty-states"
        case text
        case layout
        case lists
        case setup

        var title: String {
            rawValue.replacingOccurrences(of: "-", with: " ").capitalized
        }
    }

    var opensAt: Section?

    var body: some View {
        ScrollViewReader { proxy in
            VaultPage {
                ForEach(Section.allCases, id: \.self) { section in
                    VStack(alignment: .leading, spacing: VaultSpacing.m) {
                        VaultSectionHeader(section.title)
                        samples(for: section)
                    }
                    .id(section)
                }
            }
            .task {
                if let opensAt {
                    proxy.scrollTo(opensAt, anchor: .top)
                }
            }
        }
        .navigationTitle(Text(verbatim: "Components"))
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func samples(for section: Section) -> some View {
        switch section {
        case .buttons: ButtonSamples()
        case .links: LinkSamples()
        case .cards: CardSamples()
        case .rows: RowSamples()
        case .status: StatusSamples()
        case .marks: MarkSamples()
        case .heroes: HeroSamples()
        case .actionCards: ActionCardSamples()
        case .notices: NoticeSamples()
        case .noticeBlocks: NoticeBlockSamples()
        case .emptyStates: EmptyStateSamples()
        case .text: TextSamples()
        case .layout: LayoutSamples()
        case .lists:
            ListSamples()
            ListRowSamples()
        case .setup: SetupSamples()
        }
    }
}

/// Names the sample below it where the sample's own text cannot.
struct GalleryCaption: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Color.vaultSecondaryLabel)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, VaultSpacing.xs)
    }
}

/// Texts long enough to wrap at the default size on every iPhone.
enum GalleryText {
    static let longTitle = "Research Archive and Reading Notes for the Autumn Term"
    static let longMessage = "Three notes were changed on this iPhone and on MacBook at the same time. Open each one, compare the two versions, and choose which to keep."
}

extension VaultTone {
    static let galleryCases: [VaultTone] = [.neutral, .accent, .success, .starting, .attention, .error, .info, .inactive]

    /// A switch, so a new tone does not compile until it has a name here; it
    /// then belongs in `galleryCases` too.
    var galleryName: String {
        switch self {
        case .neutral: "Neutral"
        case .accent: "Accent"
        case .success: "Success"
        case .starting: "Starting"
        case .attention: "Attention"
        case .error: "Error"
        case .info: "Info"
        case .inactive: "Inactive"
        }
    }
}
#endif
