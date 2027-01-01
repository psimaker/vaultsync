import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Shared UI component kit
//
// The reusable building blocks of the design. Each replaces a pattern that was
// hand-rebuilt across many views, so "what a status / card / row looks like"
// is edited once here instead of at dozens of call sites. All consume the
// tokens in Theme.swift (colors, tones, spacing, radius, the SyncStatus
// registry). The #187 kit — page, hero, card group, row, chip, buttons —
// implements the approved "calm, status-first" canvas.
//
// App-only (not in the widget target), so these may use `L10n`.

// MARK: Status primitives

/// The savings tag on the subscription plan picker ("Save N%"). It carries
/// the primary button's measured pair — `vaultOnAccent` on
/// `vaultAccentProminent`, at least 4.8:1 in light, dark and Increase
/// Contrast (#199) — because it sits right above the Subscribe button.
/// Every other short state word uses `StatusChip`.
struct StatusTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(Color.vaultOnAccent)
            // Wraps instead of cutting off: at the accessibility text sizes
            // a cut tag lost its number ("Ahorra…", #352). The corner radius
            // is clamped to half the height, so one line still reads as a
            // capsule; two lines keep their corners clear of the text.
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, VaultSpacing.s)
            .padding(.vertical, VaultSpacing.xxs)
            .background(Color.vaultAccentProminent, in: RoundedRectangle(cornerRadius: VaultRadius.control, style: .continuous))
    }
}

/// An attention/error card: status glyph + title + plain-language message + a real
/// primary action button (≥44pt) and optional secondary link. Replaces the
/// icon+title+message+remediation block that was hand-rebuilt at least three times,
/// and turns prose "go to Settings" remediations into a tappable action.
///
/// #187: urgent statuses render on their own wash (the canvas's "needs your
/// decision" card) instead of a 4pt accent strip; the status word stays in
/// the VoiceOver value because the wash alone carries no meaning.
///
/// In the redesign it is a notice: the status's mark, the texts and the
/// actions, on a wash or directly on the page.
struct ActionCard: View {
    enum Ground: Equatable {
        case wash
        case card
        case page
    }

    let status: SyncStatus
    let title: String
    var message: String?
    var actionTitle: String?
    var action: (() -> Void)?
    var secondary: (() -> AnyView)?

    var body: some View {
        switch DesignRevision.current {
        case .classic: classic
        case .next: next
        }
    }

    nonisolated static func ground(for status: SyncStatus, in revision: DesignRevision) -> Ground {
        if status.isUrgent { return .wash }
        return revision == .classic ? .card : .page
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: VaultSpacing.m) {
            HStack(alignment: .top, spacing: VaultSpacing.m) {
                Image(systemName: status.symbolName)
                    .font(.title3)
                    .foregroundStyle(status.tint)
                    .vaultLeadingSlot()
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: VaultSpacing.xs) {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.vaultLabel)
                        .fixedSize(horizontal: false, vertical: true)
                    if let message {
                        Text(message)
                            .font(.subheadline)
                            .foregroundStyle(Color.vaultSecondaryLabel)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(status.label)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.vault(.primary, compact: true))
            }
            if let secondary {
                secondary()
            }
        }
        .padding(VaultSpacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .vaultCard(tone: Self.ground(for: status, in: .classic) == .wash ? status.tone : nil)
    }

    @ViewBuilder
    private var next: some View {
        if Self.ground(for: status, in: .next) == .wash {
            notice
                .modifier(NoticeWash(tone: status.tone))
        } else {
            notice
        }
    }

    private var notice: some View {
        VStack(alignment: .leading, spacing: VaultSpacing.m) {
            GlyphBesideText {
                VaultMarkView(status.mark)
                    .foregroundStyle(status.tone.text)
                    .centeredOnFirstLine()
                VStack(alignment: .leading, spacing: VaultSpacing.s) {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.vaultLabel)
                    if let message {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(Color.vaultSecondaryLabel)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(status.label)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.vault(.primary, compact: true))
                    .padding(.top, VaultSpacing.s)
            }
            if let secondary {
                secondary()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A copyable monospaced field for genuine machine strings — Device IDs, `.stignore`
/// globs, `docker run` commands. Tap to copy with a haptic + visual confirmation.
/// This "monospace-as-identity, tap-to-copy" treatment is the Vault OS signature:
/// the domain reality is a first-class citizen, not a leak to apologize for.
struct MonoField: View {
    let text: String
    var accessibilityName: String?

    @State private var copied = false

    var body: some View {
        Button {
            #if canImport(UIKit)
            UIPasteboard.general.string = text
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            withAnimation(.snappy) { copied = true }
            // Revert the affordance so the field doesn't latch on "copied" forever.
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                withAnimation(.snappy) { copied = false }
            }
        } label: {
            switch DesignRevision.current {
            case .classic: classic
            case .next: next
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityName ?? text)
        .accessibilityValue(copied ? L10n.tr("Copied") : "")
        .accessibilityHint(L10n.tr("Double tap to copy"))
        .accessibilityAddTraits(.isButton)
    }

    private var classic: some View {
        HStack(alignment: .top, spacing: VaultSpacing.s) {
            Text(text)
                .font(.vaultMono(.footnote))
                .lineLimit(3)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .foregroundStyle(copied ? Color.statusSuccess : Color.vaultAccent)
                .accessibilityHidden(true)
        }
        .padding(VaultSpacing.m)
        .background(
            Color.vaultNeutralFill,
            in: RoundedRectangle(cornerRadius: VaultRadius.control, style: .continuous)
        )
    }

    /// A row on the page with the whole text: one that is cut in the middle
    /// cannot be compared with the one on another device.
    private var next: some View {
        HStack(alignment: .firstTextBaseline, spacing: VaultSpacing.m) {
            Self.whole(text)
                .foregroundStyle(Color.vaultLabel)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(text)
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .foregroundStyle(copied ? Color.statusSuccess : Color.vaultAccentText)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }

    /// The text with no hyphen but its own: in German the system adds one where
    /// a line ends inside a group, and the ID shown is no longer the device's.
    static func whole(_ text: String) -> some View {
        ExactText(text, in: .next)
            .font(.vaultMono(.subheadline))
    }
}

/// A file's name, a path, a pattern or an address. In the redesign its lines
/// end at its own signs, and the system adds no hyphen, which would read as a
/// part of it. The released look draws a plain text.
struct ExactText: View {
    let text: String
    let isExact: Bool
    let staysWithSystem: Bool

    init(_ text: String, isExact: Bool = true, in revision: DesignRevision = .current) {
        self.text = text
        self.isExact = isExact && Self.keepsLetters(of: text, in: revision)
        staysWithSystem = isExact && Self.staysWithSystem(text, in: revision)
    }

    var body: some View {
        if isExact {
            Text(Self.breakingAtSigns(text))
                .unhyphenated()
                .accessibilityLabel(Text(spoken: text))
        } else {
            Text(text)
                .systemTypesetting(staysWithSystem)
        }
    }

    /// Whether a text gets no hyphen but its own. One that holds Chinese, Japanese
    /// or Korean stays with the system: on an iPhone in Chinese or Japanese it then
    /// keeps the words of a line whole, also where the app speaks English.
    nonisolated static func keepsLetters(of text: String, in revision: DesignRevision = .current) -> Bool {
        revision == .next && !text.holdsHanKanaOrHangul
    }

    /// The other texts of the redesign that show a name or a note as it is.
    nonisolated static func staysWithSystem(_ text: String, in revision: DesignRevision = .current) -> Bool {
        revision == .next && text.holdsHanKanaOrHangul
    }

    /// Lets a line end after a hyphen, a slash and a dot between digits, and before
    /// a file's ending or a colon. Beside a digit or an ending the system breaks at
    /// any character instead. Only for showing, never for a copy.
    nonisolated static func breakingAtSigns(_ text: String) -> String {
        text.replacing(/([-\/]|\.(?=\d))|[.:]/) { sign in
            sign.output.1 == nil ? "\u{200B}\(sign.output.0)" : "\(sign.output.0)\u{200B}"
        }
    }
}

extension View {
    /// For commands, paths and patterns: where a line ends inside a word, the
    /// system adds a hyphen, which would read as a part of them.
    /// Not with `isEnabled`: switched off, it still takes a long text two to three
    /// times as long to open before iOS 27.
    @ViewBuilder
    func unhyphenated(_ isExact: Bool = true) -> some View {
        if isExact { typesettingLanguage(.withoutHyphens) } else { self }
    }

    /// Takes a text out of what `keepingGermanTextWhole` sets for the app.
    func systemTypesetting(_ isSystem: Bool = true) -> some View {
        modifier(SystemTypesetting(isSystem: isSystem))
    }
}

extension Text {
    /// What a screen reader is given for a text drawn with `unhyphenated`, whose
    /// language would otherwise reach it as the one to speak.
    init(spoken text: String) {
        self = Text(text).typesettingLanguage(.automatic)
    }
}

extension String {
    /// For a sentence that names a command's option: in the redesign no line
    /// ends inside "--doctor", where the rest would read as the option.
    func keepingOptionsWhole(in revision: DesignRevision = .current) -> String {
        revision == .classic ? self : replacingOccurrences(of: "--", with: "--\u{2060}")
    }

    /// Also the single letters that a file system splits a Korean name into, and
    /// the narrow forms of Kana and Hangul.
    var holdsHanKanaOrHangul: Bool {
        unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x1100...0x11FF, 0x2E80...0x9FFF, 0xA960...0xA97F, 0xAC00...0xD7FF, 0xF900...0xFAFF,
                 0xFF66...0xFFDC, 0x1AFF0...0x1B16F, 0x20000...0x3FFFF: true
            default: false
            }
        }
    }
}

// MARK: - Card surface

private struct VaultCardModifier: ViewModifier {
    var tone: VaultTone?
    var radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                // The wash is composited over the card surface, not over the
                // page: the text-on-wash tokens were measured against
                // wash-over-white (light) / wash-over-#171D20 (dark).
                ZStack {
                    Color.vaultSurface
                    if let tone {
                        tone.fill
                    }
                }
                .clipShape(shape)
            }
            .overlay {
                // A tinted card draws no hairline — the wash is its edge.
                if tone == nil {
                    shape.strokeBorder(Color.vaultHairline, lineWidth: 1)
                }
            }
    }
}

extension View {
    /// Standard card surface (#187): white / slate-dark card, 16pt continuous
    /// corners, a slate hairline — or, with a tone, that tone's wash and no
    /// hairline (the canvas's "needs your decision" and "waiting for you"
    /// cards).
    func vaultCard(tone: VaultTone? = nil, radius: CGFloat = VaultRadius.card) -> some View {
        modifier(VaultCardModifier(tone: tone, radius: radius))
    }
}

// MARK: - Page scaffold (#187)

/// A scrolling page on the vault background: the gutter as side margin, 12pt
/// between cards, and a readable-width column on iPad so cards never stretch
/// across a 13-inch screen. Navigation chrome (large title, toolbar) stays the
/// system's, which keeps Liquid Glass on iOS 26 and classic bars on iOS 18.
struct VaultPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: VaultSpacing.m) {
                content
            }
            .frame(maxWidth: VaultMetrics.readableWidth, alignment: .leading)
            .padding(.horizontal, VaultSpacing.gutter)
            .padding(.top, VaultSpacing.s)
            .padding(.bottom, VaultSpacing.xl)
            .frame(maxWidth: .infinity)
        }
        .background(Color.vaultBackground.ignoresSafeArea())
        .background {
            if DesignRevision.current == .next { NavigationBarMargin() }
        }
    }
}

/// Header above a card group: an uppercase caption in the released look, a
/// heading in the redesign.
struct VaultSectionHeader: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        switch DesignRevision.current {
        case .classic: classic
        case .next: next
        }
    }

    private var classic: some View {
        Text(title)
            .font(.vaultSectionHeader)
            .textCase(.uppercase)
            .tracking(0.4)
            .foregroundStyle(Color.vaultSecondaryLabel)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, VaultSpacing.xs)
            .padding(.top, VaultSpacing.s)
            .accessibilityAddTraits(.isHeader)
    }

    /// 30pt below what comes before and 6pt above its rows, measured to the
    /// neighbors: the page's own spacing is part of both.
    private var next: some View {
        Text(title)
            .font(.vaultSectionHeader)
            .foregroundStyle(Color.vaultLabel)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 30 - VaultSpacing.m)
            .padding(.bottom, 6 - VaultSpacing.m)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Stacks its children as rows with hairline dividers between them: on a
/// card in the released look; in the redesign directly on the page, or on the
/// tone's wash. Conditional and `ForEach` children flatten into individual
/// rows, and a group whose children all resolve to nothing draws nothing.
struct VaultCardGroup<Content: View>: View {
    var tone: VaultTone?
    @ViewBuilder var content: Content

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(tone: VaultTone? = nil, @ViewBuilder content: () -> Content) {
        self.tone = tone
        self.content = content()
    }

    private var toneInset: CGFloat { VaultRowRules.toneInset(in: .current, at: dynamicTypeSize) }

    var body: some View {
        Group(subviews: content) { rows in
            if !rows.isEmpty {
                switch DesignRevision.current {
                case .classic: card(rows, radius: VaultRadius.card)
                case .next where tone != nil: card(rows, radius: VaultRadius.button)
                case .next: stack(rows, dividerInset: 0)
                }
            }
        }
        .environment(\.vaultRowInset, tone == nil ? 0 : toneInset)
    }

    private func card(_ rows: SubviewsCollection, radius: CGFloat) -> some View {
        stack(rows, dividerInset: toneInset)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .vaultCard(tone: tone, radius: radius)
    }

    private func stack(_ rows: SubviewsCollection, dividerInset: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(rows) { row in
                row
                if row.id != rows.last?.id {
                    Rectangle()
                        .fill(Color.vaultHairline)
                        .frame(height: 1)
                        .padding(.horizontal, dividerInset)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension EnvironmentValues {
    /// Side inset of a row in the redesign: none on the page, the wash's
    /// margin in a toned group.
    @Entry var vaultRowInset: CGFloat = 0
    /// Whether the row is the label of a `.vaultRow` button.
    @Entry var vaultRowIsButton = false
}

/// The choices a row makes by design revision and state, apart from the view
/// so that tests can ask for both revisions.
enum VaultRowRules {
    static func title(in revision: DesignRevision, isButton: Bool, isEnabled: Bool) -> KeyPath<VaultPalette, Color> {
        revision == .next && isButton && !isEnabled ? \.vaultSecondaryLabel : \.vaultLabel
    }

    /// `tint` is the caller's. A disabled row button drops it, so that glyph
    /// and title are muted together.
    static func glyph(
        in revision: DesignRevision, isButton: Bool, isEnabled: Bool, tint: Color? = nil,
        palette: VaultPalette = .current
    ) -> Color {
        if revision == .next, isButton, !isEnabled { return palette.vaultSecondaryLabel }
        if let tint { return tint }
        if revision == .classic { return palette.vaultAccent }
        return isButton ? palette.vaultAccentText : palette.vaultSecondaryLabel
    }

    /// The redesign draws outlines only. The mode some symbols pick for
    /// themselves fills a part of them, like the screen of a laptop.
    static func symbolMode(in revision: DesignRevision) -> SymbolRenderingMode? {
        revision == .classic ? nil : .monochrome
    }

    /// Between the edge of a toned group and its rows. A wash of the redesign has
    /// one margin, whether it holds rows or a notice.
    static func toneInset(in revision: DesignRevision, at size: DynamicTypeSize) -> CGFloat {
        revision == .classic ? VaultSpacing.l : NoticeWash.margin(at: size)
    }

    /// Whether the value moves from the trailing edge to a line of its own.
    static func stacksValue(in revision: DesignRevision, isAccessibilitySize: Bool) -> Bool {
        revision == .next && isAccessibilitySize
    }

    /// The width of a value at the trailing edge: what it needs, at most 43 %
    /// of the row.
    static func valueWidth(ideal: CGFloat, in row: CGFloat) -> CGFloat {
        min(ideal, row * 0.43)
    }
}

/// One row in a `VaultCardGroup`: leading glyph, title, optional subtitle and
/// value, trailing accessory. The text pair reads as one VoiceOver element; a
/// trailing button stays independently focusable.
struct VaultRow<Trailing: View>: View {
    let title: String
    var subtitle: String?
    /// A short fact at the trailing edge ("310 notes"), before `trailing`.
    var value: String?
    var systemImage: String?
    /// Without a tint of its own the glyph takes the one of `VaultRowRules`.
    var iconTint: Color?
    var monospacedSubtitle: Bool
    /// The title is a file's path, which the redesign shows letter by letter.
    var exactTitle: Bool
    /// A spinner replaces the glyph (e.g. a device reconnecting).
    var busy: Bool
    @ViewBuilder var trailing: Trailing

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.vaultRowIsButton) private var isButton
    @Environment(\.vaultRowInset) private var inset
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        _ title: String,
        subtitle: String? = nil,
        value: String? = nil,
        systemImage: String? = nil,
        iconTint: Color? = nil,
        monospacedSubtitle: Bool = false,
        exactTitle: Bool = false,
        busy: Bool = false,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.systemImage = systemImage
        self.iconTint = iconTint
        self.monospacedSubtitle = monospacedSubtitle
        self.exactTitle = exactTitle
        self.busy = busy
        self.trailing = trailing()
    }

    var body: some View {
        switch DesignRevision.current {
        case .classic: classic
        case .next: next
        }
    }

    private var classic: some View {
        HStack(spacing: VaultSpacing.m) {
            leadingGlyph
            VStack(alignment: .leading, spacing: VaultSpacing.xxs) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(Color.vaultLabel)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle)
                        .font(monospacedSubtitle ? .vaultMono(.footnote) : .footnote)
                        .foregroundStyle(Color.vaultSecondaryLabel)
                        .lineLimit(monospacedSubtitle ? 3 : nil)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: !monospacedSubtitle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            valueText
            trailing
        }
        .padding(.horizontal, VaultSpacing.l)
        .padding(.vertical, 10)
        .frame(minHeight: VaultMetrics.rowMinHeight)
        .contentShape(Rectangle())
    }

    private var next: some View {
        let stacksValue = VaultRowRules.stacksValue(in: .next, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
        let titleColor = VaultRowRules.title(in: .next, isButton: isButton, isEnabled: isEnabled)
        return HStack(spacing: VaultSpacing.m) {
            VaultRowValueLayout {
                HStack(spacing: VaultSpacing.m) {
                    leadingGlyph
                    VStack(alignment: .leading, spacing: VaultSpacing.xs) {
                        ExactText(title, isExact: exactTitle)
                            .font(.body.weight(.medium))
                            .foregroundStyle(VaultPalette.current[keyPath: titleColor])
                        if let subtitle {
                            ExactText(subtitle, isExact: monospacedSubtitle)
                                .font(monospacedSubtitle ? .vaultMono(.subheadline) : .subheadline)
                                .foregroundStyle(Color.vaultSecondaryLabel)
                        }
                        if stacksValue { valueText }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !stacksValue {
                    valueText
                        .multilineTextAlignment(.trailing)
                }
            }
            .accessibilityElement(children: .combine)
            trailing
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 14)
        .frame(minHeight: VaultMetrics.rowMinHeight)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var leadingGlyph: some View {
        if busy {
            ProgressView()
                .vaultLeadingSlot()
                .accessibilityHidden(true)
        } else if let systemImage {
            Image(systemName: systemImage)
                .symbolRenderingMode(VaultRowRules.symbolMode(in: .current))
                .font(.title3)
                .foregroundStyle(VaultRowRules.glyph(
                    in: .current, isButton: isButton, isEnabled: isEnabled, tint: iconTint
                ))
                .vaultLeadingSlot()
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var valueText: some View {
        if let value {
            Text(value)
                .font(.subheadline)
                .foregroundStyle(Color.vaultSecondaryLabel)
        }
    }
}

/// A row's glyph and texts, and its value at the trailing edge; both wrap
/// within their widths.
private struct VaultRowValueLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = proposals(for: proposal.width, subviews).enumerated().map { subviews[$0].sizeThatFits($1) }
        let needed = sizes.map(\.width).reduce(0, +) + VaultSpacing.m * CGFloat(max(sizes.count - 1, 0))
        return CGSize(width: proposal.width ?? needed, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, proposal) in proposals(for: bounds.width, subviews).enumerated() {
            let isValue = index > 0
            subviews[index].place(
                at: CGPoint(x: isValue ? bounds.maxX : bounds.minX, y: bounds.midY),
                anchor: isValue ? .trailing : .leading,
                proposal: proposal
            )
        }
    }

    private func proposals(for width: CGFloat?, _ subviews: Subviews) -> [ProposedViewSize] {
        guard let width, subviews.count == 2 else {
            return subviews.map { _ in ProposedViewSize(width: width, height: nil) }
        }
        let value = VaultRowRules.valueWidth(ideal: subviews[1].sizeThatFits(.unspecified).width, in: width)
        return [max(width - value - VaultSpacing.m, 0), value].map { ProposedViewSize(width: $0, height: nil) }
    }
}

/// The leading glyph column of rows and cards. Its 28pt width at the
/// default text size scales with the `.title3` glyph it holds: a fixed
/// width let the glyph outgrow it at accessibility sizes and run into the
/// text beside it (#209). The row's 12pt spacing then always stays clear.
private struct VaultLeadingSlot: ViewModifier {
    @ScaledMetric(relativeTo: .title3) private var width: CGFloat = 28

    func body(content: Content) -> some View {
        content.frame(width: width)
    }
}

extension View {
    /// Puts a `.title3` glyph (or a spinner in its place) in the leading
    /// column of a row or card.
    func vaultLeadingSlot() -> some View {
        modifier(VaultLeadingSlot())
    }
}

/// Disclosure chevron for navigating rows.
struct VaultChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(DesignRevision.current == .classic ? .semibold : .medium))
            .foregroundStyle(Color.vaultSecondaryLabel)
            .accessibilityHidden(true)
    }
}

/// The status at the end of a row: a 10pt dot in the released look, the
/// status's mark in the redesign. Decorative: the row's subtitle carries the
/// status word, so it is hidden from VoiceOver.
struct StatusDot: View {
    enum Form: Equatable {
        case dot
        case mark(VaultMark)
        case nothing
    }

    var status: SyncStatus?

    var body: some View {
        let color = status?.tint ?? Color.statusInactive
        switch Self.form(of: status, in: .current) {
        case .dot:
            Circle()
                .fill(color)
                .frame(width: VaultMetrics.statusDotSize, height: VaultMetrics.statusDotSize)
                .accessibilityHidden(true)
        case .mark(let mark):
            VaultMarkView(mark, side: 18)
                .foregroundStyle(color)
        case .nothing:
            EmptyView()
        }
    }

    /// In the redesign a row without a status ends without a mark: every mark
    /// names a state, and the row's words say that none is known.
    nonisolated static func form(of status: SyncStatus?, in revision: DesignRevision) -> Form {
        switch revision {
        case .classic: .dot
        case .next: status.map { .mark($0.mark) } ?? .nothing
        }
    }
}

/// Capsule chip for short facts and states ("2 vaults", "Cloud Relay
/// active"). Tone picks wash + text together, so contrast holds. In the
/// redesign the symbol and the text stand without a capsule.
struct StatusChip: View {
    let text: String
    var tone: VaultTone = .neutral
    var systemImage: String?

    var body: some View {
        switch DesignRevision.current {
        case .classic: classic
        case .next: next
        }
    }

    private var classic: some View {
        HStack(spacing: VaultSpacing.xs) {
            if let systemImage {
                Image(systemName: systemImage)
                    .accessibilityHidden(true)
            }
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.vaultChip)
        .foregroundStyle(Self.color(of: tone, in: .classic))
        .padding(.horizontal, 10)
        .padding(.vertical, VaultSpacing.xs)
        .background(tone.fill, in: Capsule())
    }

    private var next: some View {
        HStack(alignment: .firstTextBaseline, spacing: VaultSpacing.xs) {
            if let systemImage {
                Image(systemName: systemImage)
                    .accessibilityHidden(true)
            }
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(Self.color(of: tone, in: .next))
    }

    /// The color of symbol and text. A neutral fact is muted in the redesign,
    /// where no wash sets it apart from the text around it.
    nonisolated static func color(
        of tone: VaultTone, in revision: DesignRevision, palette: VaultPalette = .current
    ) -> Color {
        revision == .next && tone == .neutral ? palette.vaultSecondaryLabel : tone.text(in: palette)
    }
}

/// The one status hero per screen (#187): a round status well, the title in
/// hero type, a subtitle, and a wrapping row of chips; in the redesign a
/// status line with the chips below, without a card. Reads as ONE VoiceOver
/// element: title as label, subtitle and chips as the value.
struct StatusHeroCard<Chips: View>: View {
    let status: SyncStatus
    let title: String
    var subtitle: String?
    /// Glyph override for heroes that are not a sync status (Cloud Relay).
    var systemImage: String?
    /// Spinner in the well instead of the glyph (reconnecting).
    var busy: Bool
    /// Trailing chevron when the whole card is a button.
    var showsDisclosure: Bool
    @ViewBuilder var chips: Chips

    init(
        status: SyncStatus,
        title: String,
        subtitle: String? = nil,
        systemImage: String? = nil,
        busy: Bool = false,
        showsDisclosure: Bool = false,
        @ViewBuilder chips: () -> Chips = { EmptyView() }
    ) {
        self.status = status
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.busy = busy
        self.showsDisclosure = showsDisclosure
        self.chips = chips()
    }

    var body: some View {
        switch DesignRevision.current {
        case .classic: classic
        case .next: next
        }
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            VaultFlowLayout(spacing: VaultSpacing.s) {
                chips
            }
        }
        .padding(VaultSpacing.gutter)
        .frame(maxWidth: .infinity, alignment: .leading)
        .vaultCard(radius: VaultRadius.hero)
        .accessibilityElement(children: .combine)
    }

    private var next: some View {
        VStack(alignment: .leading, spacing: VaultSpacing.m) {
            header
            Group(subviews: chips) { facts in
                if !facts.isEmpty {
                    VaultFlowLayout(spacing: VaultSpacing.l, lineSpacing: VaultSpacing.s) {
                        ForEach(facts) { $0 }
                    }
                }
            }
        }
        .frame(
            maxWidth: .infinity, minHeight: showsDisclosure ? VaultMetrics.compactButtonHeight : nil,
            alignment: .leading
        )
        // Without a card, a button around the hero would react on its text only.
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var header: some View {
        HStack(spacing: VaultSpacing.m) {
            VaultHeroHeader(
                tone: status.tone,
                systemImage: systemImage ?? status.wellSymbolName,
                title: title,
                subtitle: subtitle,
                pulses: status == .syncing,
                busy: busy
            )
            if showsDisclosure {
                VaultChevron()
            }
        }
    }
}

/// The top of a hero card: the round well and the title pair. Its own
/// component so a hero that also holds a button (the Cloud Relay
/// celebration) can keep that button focusable outside the combined text.
/// Takes a tone and an explicit pulse rather than a `SyncStatus`, so a hero
/// that is not a sync state (Cloud Relay, M2's pairing steps) neither
/// borrows a status's spoken label nor its transfer animation.
///
/// In the redesign it is a status line, and nothing pulses.
struct VaultHeroHeader: View {
    let tone: VaultTone
    let systemImage: String
    let title: String
    var subtitle: String?
    /// Pulse the glyph — an active transfer, nothing else.
    var pulses = false
    /// Spinner in the well instead of the glyph (reconnecting).
    var busy = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch DesignRevision.current {
        case .classic: classic
        case .next: next
        }
    }

    private var next: some View {
        StatusLine(glyph: Self.glyph(for: systemImage, busy: busy), text: title, tone: tone, detail: subtitle)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What the redesign draws in the mark's place. Callers name the bare
    /// glyph a status has in a round well; without the well, the status's
    /// mark replaces it. Any other symbol is the hero's own and stays.
    nonisolated static func glyph(for systemImage: String, busy: Bool) -> StatusLine.Glyph {
        if busy { return .spinner }
        let status = SyncStatus.allCases.first { $0.wellSymbolName == systemImage }
        return status.map { .mark($0.mark) } ?? .symbol(systemImage)
    }

    private var classic: some View {
        HStack(spacing: VaultSpacing.m) {
            ZStack {
                Circle()
                    .fill(tone.fill)
                if busy {
                    ProgressView()
                        .tint(tone.tint)
                } else {
                    Image(systemName: systemImage)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(tone.tint)
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.pulse, isActive: pulses && !reduceMotion)
                }
            }
            .frame(width: VaultMetrics.heroIconSize, height: VaultMetrics.heroIconSize)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: VaultSpacing.xxs) {
                Text(title)
                    .font(.vaultHeroTitle)
                    .foregroundStyle(Color.vaultLabel)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(Color.vaultSecondaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Left-to-right wrapping layout for chips: as many per line as fit, the
/// rest on the next line. A chip wider than the line wraps its own text.
struct VaultFlowLayout: Layout {
    var spacing: CGFloat = VaultSpacing.s
    /// Between lines; as wide as `spacing` unless set.
    var lineSpacing: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        for row in rows {
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + row.y),
                    proposal: ProposedViewSize(item.size)
                )
            }
        }
    }

    private struct Item {
        let index: Int
        let x: CGFloat
        let size: CGSize
    }

    private struct Row {
        var y: CGFloat
        var height: CGFloat = 0
        var width: CGFloat = 0
        var items: [Item] = []
    }

    private func arrange(width maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row(y: 0)
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let x = current.items.isEmpty ? 0 : current.width + spacing
            if !current.items.isEmpty, x + size.width > maxWidth {
                rows.append(current)
                current = Row(y: current.y + current.height + (lineSpacing ?? spacing))
                current.items.append(Item(index: index, x: 0, size: size))
                current.width = size.width
                current.height = size.height
            } else {
                current.items.append(Item(index: index, x: x, size: size))
                current.width = x + size.width
                current.height = max(current.height, size.height)
            }
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }
}

/// Short note on a tinted wash (e.g. "the optional Cloud Relay lives on the
/// Relay tab"): glyph + footnote, one VoiceOver element.
struct VaultNotice: View {
    let systemImage: String
    let text: String
    var tone: VaultTone = .info

    var body: some View {
        switch DesignRevision.current {
        case .classic: classic
        case .next: next
        }
    }

    private var classic: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tone.tint)
                .accessibilityHidden(true)
            Text(text)
                .font(.footnote)
                .foregroundStyle(Color.vaultLabel)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .vaultCard(tone: tone, radius: VaultRadius.button)
        .accessibilityElement(children: .combine)
    }

    private var next: some View {
        GlyphBesideText {
            Image(systemName: systemImage)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(tone.tint)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(Color.vaultLabel)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
        .modifier(NoticeWash(tone: tone))
        .accessibilityElement(children: .combine)
    }
}

/// Designed empty / gone state: glyph, title, optional message, optional
/// actions. Centered in a card in the released look, at the page's leading
/// edge in the redesign.
struct VaultEmptyState<Actions: View>: View {
    let systemImage: String
    let title: String
    var message: String?
    @ViewBuilder var actions: Actions

    init(
        systemImage: String,
        title: String,
        message: String? = nil,
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.systemImage = systemImage
        self.title = title
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        switch DesignRevision.current {
        case .classic: classic
        case .next: next
        }
    }

    private var classic: some View {
        VStack(spacing: VaultSpacing.m) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(Color.vaultAccent)
                .frame(width: 56, height: 56)
                .background(Color.vaultAccentFill, in: Circle())
                .accessibilityHidden(true)
            VStack(spacing: VaultSpacing.xs) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Color.vaultLabel)
                if let message {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(Color.vaultSecondaryLabel)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            actions
        }
        .padding(VaultSpacing.gutter)
        .frame(maxWidth: .infinity)
        .vaultCard()
    }

    private var next: some View {
        VStack(alignment: .leading, spacing: VaultSpacing.m) {
            Image(systemName: systemImage)
                .symbolRenderingMode(.monochrome)
                .font(.title2)
                .foregroundStyle(Color.vaultSecondaryLabel)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: VaultSpacing.s) {
                Text(title)
                    .font(.vaultSectionHeader)
                    .foregroundStyle(Color.vaultLabel)
                if let message {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(Color.vaultSecondaryLabel)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            actions
        }
        .padding(.vertical, VaultSpacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Two or three buttons: one per line in the redesign; in the released look
/// side by side, stacked once Dynamic Type reaches the accessibility sizes so
/// no label gets squeezed into a sliver.
struct VaultButtonRow<Content: View>: View {
    @ViewBuilder var content: Content

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let stacks = VaultButtonStyle.stacks(in: .current, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
        let layout = stacks
            ? AnyLayout(VStackLayout(spacing: VaultSpacing.s))
            : AnyLayout(HStackLayout(alignment: .top, spacing: VaultSpacing.s))
        layout {
            content
        }
    }
}

// MARK: - Buttons (#187)

/// Full-width rounded buttons: `.primary` is filled; `.tinted`, `.neutral` and
/// `.destructive` lie on a wash in the released look and have no fill in the
/// redesign. Heights are minimums, so labels grow with Dynamic Type.
struct VaultButtonStyle: ButtonStyle {
    enum Kind {
        case primary
        case tinted
        case neutral
        case destructive
    }

    var kind: Kind
    var compact = false
    /// A button whose action runs: its caller keeps it disabled, and the
    /// style still draws it at full strength (#354).
    var busy = false

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        label(configuration)
            .font(.vaultButton)
            .multilineTextAlignment(.center)
            .foregroundStyle(foreground)
            .padding(.horizontal, 18)
            .padding(.vertical, VaultSpacing.s)
            .frame(
                maxWidth: .infinity,
                minHeight: compact ? VaultMetrics.compactButtonHeight : VaultMetrics.buttonHeight
            )
            .background(background, in: RoundedRectangle(cornerRadius: VaultRadius.button, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: VaultRadius.button, style: .continuous))
            .opacity(Self.opacity(
                of: kind, in: .current, isEnabled: isEnabled, busy: busy, isPressed: configuration.isPressed
            ))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    @ViewBuilder
    private func label(_ configuration: Configuration) -> some View {
        switch DesignRevision.current {
        case .classic: configuration.label
        case .next: configuration.label.labelStyle(VaultButtonLabel())
        }
    }

    /// The strength a button is drawn at: a disabled one is dimmed to 40 %.
    /// A busy one is disabled by its caller but drawn at full strength: its
    /// spinner and text are the only sign that something runs, and dimmed
    /// they fell to about 1.3:1 on the fill (#354).
    nonisolated static func opacity(isEnabled: Bool, busy: Bool, isPressed: Bool) -> Double {
        if busy { return 1 }
        guard isEnabled else { return 0.4 }
        return isPressed ? 0.7 : 1
    }

    /// A button without a fill is not dimmed: the color of its label shows
    /// that it is disabled.
    nonisolated static func opacity(
        of kind: Kind, in revision: DesignRevision, isEnabled: Bool, busy: Bool, isPressed: Bool
    ) -> Double {
        let dims = fill(of: kind, in: revision) != nil
        return opacity(isEnabled: isEnabled || !dims, busy: busy, isPressed: isPressed)
    }

    nonisolated static func label(
        of kind: Kind, in revision: DesignRevision, isEnabled: Bool, busy: Bool
    ) -> KeyPath<VaultPalette, Color> {
        let hasFill = fill(of: kind, in: revision) != nil
        if !hasFill, !isEnabled, !busy { return \.vaultSecondaryLabel }
        switch kind {
        case .primary: return \.vaultOnAccent
        case .tinted: return \.vaultAccentText
        case .neutral: return hasFill ? \.vaultLabel : \.vaultAccentText
        case .destructive: return \.statusErrorText
        }
    }

    nonisolated static func fill(of kind: Kind, in revision: DesignRevision) -> KeyPath<VaultPalette, Color>? {
        switch (kind, revision) {
        case (.primary, _): return \.vaultAccentProminent
        case (_, .next): return nil
        case (.tinted, .classic): return \.vaultAccentFill
        case (.neutral, .classic): return \.vaultNeutralFill
        case (.destructive, .classic): return \.statusErrorFill
        }
    }

    /// Whether the buttons of a `VaultButtonRow` stand one below the other.
    nonisolated static func stacks(in revision: DesignRevision, isAccessibilitySize: Bool) -> Bool {
        revision == .next || isAccessibilitySize
    }

    private var foreground: Color {
        VaultPalette.current[keyPath: Self.label(of: kind, in: .current, isEnabled: isEnabled, busy: busy)]
    }

    private var background: Color {
        Self.fill(of: kind, in: .current).map { VaultPalette.current[keyPath: $0] } ?? .clear
    }
}

extension ButtonStyle where Self == VaultButtonStyle {
    static func vault(_ kind: VaultButtonStyle.Kind, compact: Bool = false, busy: Bool = false) -> VaultButtonStyle {
        VaultButtonStyle(kind: kind, compact: compact, busy: busy)
    }
}

/// The words of a redesigned button with its symbol beside them. A list would
/// set the symbol in a wide column of its own.
private struct VaultButtonLabel: LabelStyle {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: VaultSpacing.s) {
            if SetupRowGlyph.isShown(in: .next, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize) {
                configuration.icon
                    .imageScale(.medium)
                    .accessibilityHidden(true)
            }
            configuration.title
        }
    }
}

/// Inline text action ("Review", "How is this private?"): accent text with
/// the 44pt touch minimum.
struct VaultLinkButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        label(configuration)
            .font(DesignRevision.current == .classic ? .subheadline.weight(.semibold) : .body.weight(.medium))
            .foregroundStyle(VaultPalette.current[keyPath: Self.label(in: .current, isEnabled: isEnabled)])
            .frame(minHeight: VaultMetrics.compactButtonHeight)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }

    @ViewBuilder
    private func label(_ configuration: Configuration) -> some View {
        switch DesignRevision.current {
        case .classic: configuration.label
        case .next: configuration.label.labelStyle(VaultButtonLabel())
        }
    }

    nonisolated static func label(in revision: DesignRevision, isEnabled: Bool) -> KeyPath<VaultPalette, Color> {
        revision == .next && !isEnabled ? \.vaultSecondaryLabel : \.vaultAccentText
    }
}

extension ButtonStyle where Self == VaultLinkButtonStyle {
    static var vaultLink: VaultLinkButtonStyle { VaultLinkButtonStyle() }
}

/// Tappable card row (navigation or action): a press highlight across the
/// full row, clipped by the corners of a card or wash.
struct VaultRowButtonStyle: ButtonStyle {
    @Environment(\.vaultRowInset) private var rowInset

    func makeBody(configuration: Configuration) -> some View {
        let highlight = configuration.isPressed ? Color.vaultNeutralFill : Color.clear
        switch DesignRevision.current {
        case .classic:
            configuration.label
                .background(highlight)
                .contentShape(Rectangle())
        case .next:
            // On the page the text starts at the row's edge, so the highlight
            // reaches past it into the page margin.
            let reach: CGFloat = rowInset == 0 ? 10 : 0
            configuration.label
                .environment(\.vaultRowIsButton, true)
                .background {
                    RoundedRectangle(cornerRadius: reach == 0 ? 0 : VaultRadius.control, style: .continuous)
                        .fill(highlight)
                        .padding(.horizontal, -reach)
                }
                .contentShape(Rectangle())
        }
    }
}

extension ButtonStyle where Self == VaultRowButtonStyle {
    static var vaultRow: VaultRowButtonStyle { VaultRowButtonStyle() }
}

// MARK: - System list screens (#187)

extension View {
    /// Puts a system `List`/`Form` on the vault page background so the
    /// secondary screens that keep system rows (filters, diagnostics, setup
    /// guides) share the new canvas instead of the neutral grouped gray.
    func vaultListBackground() -> some View {
        scrollContentBackground(.hidden)
            .background(Color.vaultBackground.ignoresSafeArea())
    }

    /// Gives the rows of a system `List`/`Form` the card surface (#201), or
    /// the page ground in the redesign, whose rows lie on the page.
    /// The system row is `#1C1C1E` in dark, next to `#171D20` cards on
    /// every other screen. `listRowBackground` is a row trait: it acts on
    /// the rows and sections it is applied to, never on the `List` itself.
    func vaultListRows() -> some View {
        listRowBackground(DesignRevision.current == .classic ? Color.vaultSurface : Color.vaultBackground)
    }
}

/// A system `List` on the vault page (#201): for the secondary screens that
/// keep system rows (filters, diagnostics, setup guides, the activity log).
struct VaultList<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        switch DesignRevision.current {
        case .classic:
            List {
                Group {
                    content
                }
                .vaultListRows()
            }
            .vaultListBackground()
        case .next:
            VaultFlatList { content }
                .vaultListBackground()
        }
    }
}
