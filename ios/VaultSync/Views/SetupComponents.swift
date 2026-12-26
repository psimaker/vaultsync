import SwiftUI

// What the setup screens share: the frame of a text field in both design
// revisions, and the pieces only the redesign has (decision 114).

/// How a text field is framed in each design revision.
struct VaultFieldFrame: Equatable {
    let ground: KeyPath<VaultPalette, Color>
    let line: KeyPath<VaultPalette, Color>
    let lineWidth: CGFloat
    let radius: CGFloat

    /// The redesign's line reaches 3:1 on the page also around an empty
    /// field, because it is all that shows where the field is.
    static func frame(in revision: DesignRevision, isActive: Bool) -> VaultFieldFrame {
        switch revision {
        case .classic:
            VaultFieldFrame(
                ground: \.vaultSurface, line: isActive ? \.vaultAccent : \.vaultHairline,
                lineWidth: 1.5, radius: VaultRadius.button
            )
        case .next:
            VaultFieldFrame(
                ground: \.vaultBackground, line: isActive ? \.vaultAccentText : \.vaultSecondaryLabel,
                lineWidth: isActive ? 2 : 1, radius: VaultRadius.control
            )
        }
    }
}

/// A text field of the redesign: framed on the page, with the frame marking
/// the focus. A tap anywhere in the frame starts typing.
private struct VaultFieldModifier: ViewModifier {
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focused($isFocused)
            .foregroundStyle(Color.vaultLabel)
            .padding(.horizontal, VaultSpacing.m)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: VaultMetrics.compactButtonHeight)
            .vaultFieldFrame(isActive: isFocused)
            .onTapGesture { isFocused = true }
    }
}

extension View {
    func vaultField() -> some View {
        modifier(VaultFieldModifier())
    }

    func vaultFieldFrame(isActive: Bool) -> some View {
        let frame = VaultFieldFrame.frame(in: .current, isActive: isActive)
        let shape = RoundedRectangle(cornerRadius: frame.radius, style: .continuous)
        return background(VaultPalette.current[keyPath: frame.ground], in: shape)
            .overlay {
                shape.strokeBorder(VaultPalette.current[keyPath: frame.line], lineWidth: frame.lineWidth)
            }
            .contentShape(shape)
    }
}

/// The title of a setup step. The redesign gives it the size of a page title,
/// and one style less at the accessibility sizes, so that long words stay whole.
struct SetupTitle: View {
    let text: String
    let released: Font.TextStyle
    /// The heading is a file's name, shown letter by letter.
    var isExact = false
    var revision = DesignRevision.current

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let style = Self.style(in: revision, released: released, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
        ExactText(text, isExact: isExact, in: revision)
            .font(.system(style, weight: .bold))
            .foregroundStyle(Color.vaultLabel)
            .fixedSize(horizontal: false, vertical: true)
            // With less room the German word breaks a syllable earlier: the
            // system cuts off a hyphen that no longer fits behind its syllable.
            .padding(.trailing, style == .title && revision == .next ? VaultSpacing.s : 0)
            .accessibilityAddTraits(.isHeader)
    }

    nonisolated static func style(
        in revision: DesignRevision, released: Font.TextStyle, isAccessibilitySize: Bool
    ) -> Font.TextStyle {
        switch revision {
        case .classic: released
        case .next: isAccessibilitySize ? .title : .largeTitle
        }
    }
}

/// The circle of `VaultMark.check` without its check, for what is not chosen
/// or not done yet; a number names a step. It is hidden from VoiceOver.
struct SetupRing: View {
    var number: Int?

    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 24

    var body: some View {
        VaultMarkShape(lines: Path(ellipseIn: CGRect(x: 2, y: 2, width: 20, height: 20)))
            .frame(width: side, height: side)
            .overlay {
                if let number {
                    Text(number.formatted())
                        .font(.system(size: side * 0.54, weight: .semibold))
                }
            }
            .foregroundStyle(Color.vaultSecondaryLabel)
            .accessibilityHidden(true)
    }
}

/// A mark with the text it stands for beside it; above it at the accessibility
/// sizes, where a column beside the mark is too narrow for long words.
struct SetupMarkedText<Mark: View, Content: View>: View {
    @ViewBuilder var mark: Mark
    @ViewBuilder var content: Content

    var body: some View {
        GlyphBesideText(spacing: VaultSpacing.m) {
            mark
                .centeredOnFirstLine()
            VStack(alignment: .leading, spacing: VaultSpacing.s) {
                content
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The glyph of a row, a heading or a button, on every page of the redesign.
enum SetupRowGlyph {
    /// At the accessibility sizes the redesign leaves the glyph out: beside it
    /// and what stands at the row's end, a name would break inside a word.
    static func isShown(in revision: DesignRevision, isAccessibilitySize: Bool) -> Bool {
        revision == .classic || !isAccessibilitySize
    }

    static func symbol(_ name: String, in revision: DesignRevision, isAccessibilitySize: Bool) -> String? {
        isShown(in: revision, isAccessibilitySize: isAccessibilitySize) ? name : nil
    }
}

/// A muted note on the page, for a text that asks for nothing.
struct SetupHint: View {
    let text: String
    var systemImage: String?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(_ text: String, systemImage: String? = nil) {
        self.text = text
        self.systemImage = systemImage
    }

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
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
        .foregroundStyle(Color.vaultSecondaryLabel)
        .accessibilityElement(children: .combine)
    }
}

/// A notice of a setup step: on its tone's wash in the released look; in the
/// redesign only where the user has to act, and otherwise a hint.
struct SetupNotice: View {
    let systemImage: String
    let text: String
    let tone: VaultTone

    var body: some View {
        if Self.isHint(tone, in: .current) {
            SetupHint(text, systemImage: systemImage)
        } else {
            VaultNotice(systemImage: systemImage, text: text, tone: tone)
        }
    }

    nonisolated static func isHint(_ tone: VaultTone, in revision: DesignRevision) -> Bool {
        revision == .next && tone != .attention && tone != .error
    }
}
