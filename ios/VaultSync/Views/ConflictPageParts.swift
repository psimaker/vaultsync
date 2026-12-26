import SwiftUI

// What the page of a conflict chooses by design revision, and the pieces only
// the redesign has (decision 114).

/// The style of each choice's button.
enum ConflictButtons {
    /// The choice a page leads with: its first one that discards nothing.
    static func leading(of choices: [ConflictLabels.Choice]) -> ConflictLabels.Choice? {
        choices.first { !ConflictLabels.isDestructive($0) }
    }

    /// "Keep Current Note" and "Keep Conflict Copy" share one style, so that
    /// neither version looks safer (decisions 027 and 028).
    static func kind(
        of choice: ConflictLabels.Choice, among choices: [ConflictLabels.Choice], in revision: DesignRevision = .current
    ) -> VaultButtonStyle.Kind {
        switch choice {
        case .keepNote, .keepCopy: .neutral
        case .deleteCopy: .destructive
        case .keepBoth, .restoreNote:
            revision == .classic || choice == leading(of: choices) ? .primary : .tinted
        }
    }
}

/// The two choices that keep one version, always in one arrangement: as every
/// pair of buttons, but side by side where the height is compact, so that the
/// bar leaves room to read the versions.
struct ConflictVersionChoices<Content: View>: View {
    @ViewBuilder var content: Content

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        if Self.standSideBySide(
            in: .current, isCompactHeight: verticalSizeClass == .compact,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        ) {
            HStack(alignment: .top, spacing: VaultSpacing.s) {
                content
            }
        } else {
            VaultButtonRow {
                content
            }
        }
    }

    /// The released look leaves this to `VaultButtonRow`.
    nonisolated static func standSideBySide(
        in revision: DesignRevision, isCompactHeight: Bool, isAccessibilitySize: Bool
    ) -> Bool {
        revision == .next && isCompactHeight && !isAccessibilitySize
    }
}

/// The ground of the buttons at the bottom of the page. The redesign's is the
/// page itself, with a hairline where the text goes on beneath it.
struct ConflictBarGround: ViewModifier {
    /// How wide the buttons grow with the margins beside them. The released
    /// ones stay inside the text's width, the redesign's stand on its edges.
    nonisolated static func maxWidth(in revision: DesignRevision) -> CGFloat {
        switch revision {
        case .classic: VaultLayoutValues.classic.readableWidth
        case .next: VaultLayoutValues.next.readableWidth + 2 * VaultLayoutValues.next.gutter
        }
    }

    func body(content: Content) -> some View {
        switch DesignRevision.current {
        case .classic:
            content
                .background(.bar)
        case .next:
            content
                .background(alignment: .top) {
                    Rectangle()
                        .fill(Color.vaultHairline)
                        .frame(height: 1)
                        .ignoresSafeArea(edges: .horizontal)
                }
                .background(Color.vaultBackground)
        }
    }
}

/// The note of a conflict as the heading of its page in the redesign, with its
/// folder, the time and whose change won. One VoiceOver element, a header by
/// its title's trait: one added to the combined element has no effect.
struct ConflictHeading: View {
    let fileName: String
    let folder: String
    let date: String
    let attribution: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: VaultSpacing.s) {
            SetupTitle(text: fileName, released: .headline, isExact: true, revision: .next)
            VaultFlowLayout(spacing: VaultSpacing.l, lineSpacing: VaultSpacing.s) {
                if !folder.isEmpty {
                    fact(folder, systemImage: "folder", isExact: true)
                }
                fact(date, systemImage: "clock")
            }
            StatusLine(mark: .triangle, text: attribution, tone: .attention)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Its text starts where the one of the status line does.
    private func fact(_ text: String, systemImage: String, isExact: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            if let symbol = SetupRowGlyph.symbol(
                systemImage, in: .next, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
            ) {
                Image(systemName: symbol)
                    .frame(width: side)
                    .accessibilityHidden(true)
            }
            ExactText(text, isExact: isExact, in: .next)
        }
        .font(.callout)
        .foregroundStyle(Color.vaultSecondaryLabel)
    }
}

/// The title of a version of the note, or of the lines that differ, in the
/// redesign.
struct ConflictPartTitle: View {
    let text: String
    var systemImage: String?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var symbol: String? {
        systemImage.flatMap {
            SetupRowGlyph.symbol($0, in: .next, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: VaultSpacing.s) {
            if let symbol {
                Image(systemName: symbol)
                    .accessibilityHidden(true)
            }
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Color.vaultSecondaryLabel)
        .accessibilityAddTraits(.isHeader)
    }
}

/// How the texts of a conflict's page are set: the versions, the lines that
/// differ and their legend. The defaults are the released values.
struct ConflictText {
    var version: Font = .vaultMono(.caption)
    /// The sentence that stands where the note is missing.
    var missingNote: Font = .subheadline
    var legend: Font = .caption2
    /// A line of the diff and its sign, with the space between the two.
    var line: Font.TextStyle = .caption
    var signSpacing: CGFloat = 6
    var lineHorizontalPadding = VaultSpacing.xs
    var lineVerticalPadding = VaultSpacing.xxs
    /// Around all lines; nil is the system's default.
    var linesPadding: CGFloat?

    static func values(in revision: DesignRevision) -> ConflictText {
        switch revision {
        case .classic:
            ConflictText()
        case .next:
            ConflictText(
                version: .body, missingNote: .body, legend: .subheadline,
                line: .subheadline, signSpacing: VaultSpacing.m,
                lineHorizontalPadding: VaultSpacing.s, lineVerticalPadding: VaultSpacing.xs, linesPadding: 0
            )
        }
    }

    /// The released legend is one row, the redesign's wraps label by label.
    static func legendLayout(in revision: DesignRevision) -> any Layout {
        switch revision {
        case .classic: HStackLayout(spacing: 12)
        case .next: VaultFlowLayout(spacing: VaultSpacing.l, lineSpacing: VaultSpacing.xs)
        }
    }

    /// The released look scrolls long lines sideways below the accessibility
    /// sizes. The redesign wraps them, so that no part of a version is hidden.
    static func wraps(in revision: DesignRevision, isAccessibilitySize: Bool) -> Bool {
        revision == .next || isAccessibilitySize
    }
}

/// The system's progress view with its text in the redesign's color.
struct ConflictProgress: View {
    let text: String

    var body: some View {
        ProgressView {
            Text(text)
                .font(.callout)
                .foregroundStyle(Color.vaultSecondaryLabel)
        }
    }
}
