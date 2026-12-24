import SwiftUI

/// A notice of the redesign for what `ActionCard` cannot hold: a glyph and a
/// title, the texts that belong to them, and below them the actions at the
/// full width. It lies on its tone's wash, or directly on the page. Glyph,
/// title and texts are one VoiceOver element; the actions stay their own.
struct NoticeBlock<Texts: View, Actions: View>: View {
    let glyph: StatusLine.Glyph
    let title: String
    let tone: VaultTone
    /// A wash is for what the user has to decide or act on.
    let hasWash: Bool
    let texts: Texts
    let actions: Actions

    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 24

    init(
        glyph: StatusLine.Glyph,
        title: String,
        tone: VaultTone = .neutral,
        hasWash: Bool = false,
        @ViewBuilder texts: () -> Texts,
        @ViewBuilder actions: () -> Actions
    ) {
        self.glyph = glyph
        self.title = title
        self.tone = tone
        self.hasWash = hasWash
        self.texts = texts()
        self.actions = actions()
    }

    var body: some View {
        if hasWash {
            content
                .modifier(NoticeWash(tone: tone))
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: VaultSpacing.m) {
            GlyphBesideText {
                glyphView
                    .foregroundStyle(StatusChip.color(of: tone, in: .next))
                    .centeredOnFirstLine()
                VStack(alignment: .leading, spacing: VaultSpacing.s) {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.vaultLabel)
                    texts
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            actions
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var glyphView: some View {
        switch glyph {
        case .mark(let mark):
            VaultMarkView(mark)
        case .symbol(let name):
            Image(systemName: name)
                .symbolRenderingMode(.monochrome)
                .font(.system(size: side * 0.8))
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        case .spinner:
            ProgressView()
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        }
    }
}

/// The wash of a notice. Its margin is smaller at the accessibility sizes,
/// where a long word needs every point of the line.
struct NoticeWash: ViewModifier {
    let tone: VaultTone

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content
            .padding(.vertical, 14)
            .padding(.horizontal, Self.margin(at: dynamicTypeSize))
            .vaultCard(tone: tone, radius: VaultRadius.button)
    }

    nonisolated static func margin(at size: DynamicTypeSize) -> CGFloat {
        size.isAccessibilitySize ? VaultSpacing.s : 14
    }
}

/// A glyph with its texts beside it, or below it at the accessibility sizes:
/// there the glyph takes so much of the line that longer words would break.
struct GlyphBesideText<Content: View>: View {
    var spacing: CGFloat = VaultSpacing.s
    @ViewBuilder var content: Content

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = Self.stacks(at: dynamicTypeSize)
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VaultSpacing.s))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: spacing))
        layout {
            content
        }
    }

    nonisolated static func stacks(at size: DynamicTypeSize) -> Bool {
        size.isAccessibilitySize
    }
}

extension Font {
    /// The guidance and the help links on the cards of the home screen: small
    /// print in the released look, reading size in the redesign.
    static var noticeHint: Font {
        DesignRevision.current == .classic ? .footnote : .callout
    }

    static var noticeLink: Font {
        DesignRevision.current == .classic ? .footnote : .body.weight(.medium)
    }
}

extension String {
    /// The name of a system symbol as the revision draws it: the redesign
    /// uses outlines, where the released look also uses filled symbols.
    nonisolated func symbolName(in revision: DesignRevision) -> String {
        guard revision == .next, hasSuffix(".fill") else { return self }
        return String(dropLast(".fill".count))
    }
}
