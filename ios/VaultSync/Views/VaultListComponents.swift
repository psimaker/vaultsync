import SwiftUI

// The rows of the screens that keep a system list, in both design revisions
// (decision 114): the released look leaves them to the system, the redesign
// lays them flat on the page.

/// The redesign's system list: rows from margin to margin on the page, with
/// hairlines between the rows of a section and none around it.
struct VaultFlatList<Content: View>: View {
    @ViewBuilder var content: Content

    @State private var width: CGFloat?

    var body: some View {
        let margin = Self.margin(in: width ?? 0)
        let rowWidth = width.map { $0 - 2 * margin }
        List {
            Group {
                content
            }
            .listRowBackground(Color.vaultBackground)
            .listRowInsets(EdgeInsets(top: 10, leading: margin, bottom: 10, trailing: margin))
            .listRowSeparatorTint(.vaultHairline)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            // A row can be narrower than the list, its hairline never is.
            .alignmentGuide(.listRowSeparatorTrailing) { rowWidth ?? $0[.trailing] }
            .listSectionSeparator(.hidden)
        }
        .listStyle(.grouped)
        .listSectionSpacing(0)
        .environment(\.defaultMinListHeaderHeight, 0)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
    }

    /// The gutter, and more where the rows would outgrow the readable width.
    nonisolated static func margin(in width: CGFloat) -> CGFloat {
        max(VaultLayoutValues.next.gutter, (width - VaultLayoutValues.next.readableWidth) / 2)
    }
}

/// The header of a list section.
struct VaultListHeader: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        switch DesignRevision.current {
        case .classic:
            Text(title)
        case .next:
            VaultSectionHeader(title)
                .textCase(nil)
                .lineLimit(Self.lineLimit(for: title))
                .minimumScaleFactor(0.5)
        }
    }

    /// A single word cannot wrap: at the largest sizes it shrinks to the line
    /// instead of breaking. Chinese has no case and wraps anywhere.
    nonisolated static func lineLimit(for title: String) -> Int? {
        title.allSatisfy(\.isCased) ? 1 : nil
    }
}

/// A title with its explanation under it: the label of a toggle, or a row that
/// can only be removed.
struct VaultListText: View {
    let title: String
    let detail: String?
    var isMonospaced = false

    var body: some View {
        switch DesignRevision.current {
        case .classic:
            VStack(alignment: .leading, spacing: VaultSpacing.xxs) {
                Text(title)
                    .font(isMonospaced ? .vaultMono(.body) : .body)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        case .next:
            VStack(alignment: .leading, spacing: VaultSpacing.xs) {
                Text(title)
                    .font(isMonospaced ? .vaultMono(.body) : .body.weight(.medium))
                    .foregroundStyle(Color.vaultLabel)
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(Color.vaultSecondaryLabel)
                }
            }
            .padding(.vertical, VaultSpacing.xs)
        }
    }
}

/// A toggle in a list, with the explanation under its title.
struct VaultListToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VaultListText(title: title, detail: detail)
        }
        .tint(Color.vaultAccent)
        .modifier(VaultToggleLayout())
    }
}

/// Puts a switch below its label at the accessibility sizes of the redesign:
/// beside it, longer words would break.
struct VaultToggleLayout: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        if VaultRowRules.stacksValue(in: .current, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize) {
            content.toggleStyle(SwitchBelowLabel())
        } else {
            content
        }
    }

    /// The switch keeps the label for VoiceOver, so the visible one is hidden
    /// from it.
    private struct SwitchBelowLabel: ToggleStyle {
        func makeBody(configuration: Configuration) -> some View {
            VStack(alignment: .leading, spacing: VaultSpacing.s) {
                configuration.label
                    .accessibilityHidden(true)
                Toggle(isOn: configuration.$isOn) { configuration.label }
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        }
    }
}

/// A plain fact with a symbol, which asks for nothing.
struct VaultListFact: View {
    let text: String
    let systemImage: String

    init(_ text: String, systemImage: String) {
        self.text = text
        self.systemImage = systemImage
    }

    var body: some View {
        switch DesignRevision.current {
        case .classic:
            Label(text, systemImage: systemImage)
        case .next:
            GlyphBesideText {
                Image(systemName: systemImage)
                    .foregroundStyle(Color.vaultSecondaryLabel)
                    .vaultLeadingSlot()
                    .accessibilityHidden(true)
                Text(text)
                    .foregroundStyle(Color.vaultLabel)
            }
            .accessibilityElement(children: .combine)
            .listRowSeparator(.hidden)
        }
    }
}

/// A state in a list: a tinted label in the released look, a mark and a word
/// in the redesign.
struct VaultListStatus: View {
    let text: String
    /// The released label's symbol.
    let systemImage: String
    let tone: VaultTone
    /// The released label's text style, where it is not the row's.
    var releasedFont: Font?
    /// The redesign's mark, where it is not the tone's.
    var mark: VaultMark?

    var body: some View {
        switch DesignRevision.current {
        case .classic:
            if let releasedFont {
                label.font(releasedFont)
            } else {
                label
            }
        case .next:
            VaultListStatusLine(glyph: .mark(mark ?? Self.mark(of: tone)), text: text, tone: tone)
                .listRowSeparator(.hidden)
        }
    }

    private var label: some View {
        Label(text, systemImage: systemImage)
            .foregroundStyle(tone.tint)
    }

    nonisolated static func mark(of tone: VaultTone) -> VaultMark {
        switch tone {
        case .success: .check
        case .attention: .triangle
        case .error: .octagon
        case .neutral, .accent, .starting, .info, .inactive: .hourglass
        }
    }
}

/// A `StatusLine` whose glyph stands above the words at the accessibility
/// sizes, where longer words would break beside it.
struct VaultListStatusLine: View {
    let glyph: StatusLine.Glyph
    let text: String
    let tone: VaultTone

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: VaultSpacing.xs) {
                switch glyph {
                case .mark(let mark):
                    VaultMarkView(mark)
                case .symbol(let name):
                    Image(systemName: name)
                        .accessibilityHidden(true)
                case .spinner:
                    ProgressView()
                        .accessibilityHidden(true)
                }
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(tone.text)
            .accessibilityElement(children: .combine)
        } else {
            StatusLine(glyph: glyph, text: text, tone: tone)
        }
    }
}

extension Text {
    /// A text that says as much as a row's title: the system's black in the
    /// released look, the redesign's text color.
    func vaultListLabel() -> Text {
        DesignRevision.current == .classic ? self : foregroundStyle(Color.vaultLabel)
    }

    /// A text that explains and asks for nothing. `released` is its text style
    /// in the released look; without one the released look leaves it as it is.
    /// The system draws a text's own `.secondary` in another gray than one a
    /// text inherits, so this belongs to `Text` and `vaultListNotes` does not.
    @MainActor @ViewBuilder
    func vaultListNote(released: Font? = nil) -> some View {
        switch DesignRevision.current {
        case .classic:
            if let released {
                font(released).foregroundStyle(.secondary)
            } else {
                self
            }
        case .next:
            vaultListNotes(released: .callout)
        }
    }

    /// The placeholder of a framed field: the system's gray is too light
    /// for text in the redesign.
    static func vaultListPrompt(_ text: String) -> Text? {
        DesignRevision.current == .classic ? nil : Text(text).foregroundStyle(Color.vaultSecondaryLabel)
    }
}

extension View {
    /// The same for a section whose rows all are such texts.
    @ViewBuilder
    func vaultListNotes(released: Font) -> some View {
        switch DesignRevision.current {
        case .classic:
            font(released).foregroundStyle(.secondary)
        case .next:
            font(.callout)
                .foregroundStyle(Color.vaultSecondaryLabel)
                .textCase(nil)
                .listRowSeparator(.hidden)
        }
    }

    /// A button the released look draws as the system's: the redesign gives it
    /// the shape of `kind`, so that it is a button of its own in its row.
    @ViewBuilder
    func vaultListButton(_ kind: VaultButtonStyle.Kind = .neutral) -> some View {
        switch DesignRevision.current {
        case .classic: self
        case .next:
            // Without a fill the style's own margin only narrows the text.
            buttonStyle(.vault(kind, compact: kind != .primary))
                .padding(.horizontal, kind == .primary ? 0 : -14)
                .listRowSeparator(.hidden)
        }
    }

    /// A text field the released look draws without a frame.
    @ViewBuilder
    func vaultListField() -> some View {
        switch DesignRevision.current {
        case .classic: self
        case .next: vaultField().listRowSeparator(.hidden)
        }
    }
}
