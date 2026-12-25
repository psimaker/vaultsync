import SwiftUI
import Testing
import UIKit
@testable import VaultSync

/// What the shared components choose in each design revision (decision 114):
/// the released look keeps its choices, the redesign has its own.
@Suite("Each design revision has its own component choices")
struct RedesignComponentTests {
    static let kinds: [VaultButtonStyle.Kind] = [.primary, .tinted, .neutral, .destructive]

    @Test("The redesign has a wider margin, a lower row and a wider column")
    func layoutValues() {
        let next = VaultLayoutValues.next
        #expect([next.gutter, next.rowMinHeight, next.readableWidth] == [24, 55, 680])
    }

    // MARK: Rows

    static func glyph(
        _ revision: DesignRevision, isButton: Bool, isEnabled: Bool = true, tint: Color? = nil
    ) -> Color {
        VaultRowRules.glyph(
            in: revision, isButton: isButton, isEnabled: isEnabled, tint: tint,
            palette: revision == .classic ? .classic : .next
        )
    }

    @Test("A released row looks the same in a button, outside one, and disabled", arguments: [false, true], [false, true])
    func releasedRow(isButton: Bool, isEnabled: Bool) {
        let tint = VaultPalette.classic.statusAttention
        #expect(Self.glyph(.classic, isButton: isButton, isEnabled: isEnabled) == VaultPalette.classic.vaultAccent)
        #expect(Self.glyph(.classic, isButton: isButton, isEnabled: isEnabled, tint: tint) == tint)
        #expect(VaultRowRules.title(in: .classic, isButton: isButton, isEnabled: isEnabled) == \.vaultLabel)
    }

    @Test("In the redesign a row's glyph is accented only where a tap does something")
    func redesignedGlyph() {
        let palette = VaultPalette.next
        #expect(Self.glyph(.next, isButton: true) == palette.vaultAccentText)
        #expect(Self.glyph(.next, isButton: false) == palette.vaultSecondaryLabel)
        #expect(Self.glyph(.next, isButton: true, isEnabled: false) == palette.vaultSecondaryLabel)
    }

    @Test("A tint of the caller's wins, except in a disabled row button")
    func redesignedGlyphWithATint() {
        let palette = VaultPalette.next
        let tint = palette.statusAttention
        #expect(Self.glyph(.next, isButton: true, tint: tint) == tint)
        #expect(Self.glyph(.next, isButton: false, tint: tint) == tint)
        #expect(Self.glyph(.next, isButton: true, isEnabled: false, tint: tint) == palette.vaultSecondaryLabel)
    }

    @Test("In the redesign only a disabled row button mutes its title")
    func redesignedTitle() {
        #expect(VaultRowRules.title(in: .next, isButton: true, isEnabled: false) == \.vaultSecondaryLabel)
        #expect(VaultRowRules.title(in: .next, isButton: true, isEnabled: true) == \.vaultLabel)
        #expect(VaultRowRules.title(in: .next, isButton: false, isEnabled: false) == \.vaultLabel)
    }

    @Test("A value moves under the title at accessibility sizes in the redesign only")
    func valuePlacement() {
        #expect(VaultRowRules.stacksValue(in: .next, isAccessibilitySize: true))
        #expect(!VaultRowRules.stacksValue(in: .next, isAccessibilitySize: false))
        #expect(!VaultRowRules.stacksValue(in: .classic, isAccessibilitySize: true))
    }

    @Test("The redesign draws a row's symbol as an outline; the released look leaves it to the symbol")
    func symbolMode() {
        #expect(VaultRowRules.symbolMode(in: .classic) == nil)
        #expect(VaultRowRules.symbolMode(in: .next) != nil)
    }

    @Test("Rows on a wash have the margin of a notice in the redesign", arguments: [DynamicTypeSize.large, .accessibility5])
    func toneInset(size: DynamicTypeSize) {
        #expect(VaultRowRules.toneInset(in: .classic, at: size) == VaultSpacing.l)
        #expect(VaultRowRules.toneInset(in: .next, at: size) == NoticeWash.margin(at: size))
    }

    /// The system hyphenates a path in every language: "/pri-vate/", "Docu-ments".
    @Test("A path or a command gets no hyphen where a line ends inside a word")
    @MainActor func unhyphenated() {
        let path = Text(verbatim: "/private/var/mobile/Containers/Shared/AppGroup/Documents/Notes").font(.vaultMono(.body))
        func height(_ view: some View) -> CGFloat {
            UIHostingController(rootView: view.dynamicTypeSize(.accessibility5))
                .sizeThatFits(in: CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude)).height
        }
        #expect(height(path.unhyphenated()) < height(path))
        #expect(height(path.unhyphenated(false)) == height(path))
    }

    @Test("A value takes the width it needs, at most 43 % of the row")
    func valueWidth() {
        #expect(VaultRowRules.valueWidth(ideal: 80, in: 300) == 80)
        #expect(VaultRowRules.valueWidth(ideal: 200, in: 300) == 129)
    }

    /// Callers place such a text in the trailing slot. Moving one of them to
    /// the parameter must not change a pixel.
    @MainActor
    @Test("A released value draws as the text callers place in the trailing slot", arguments: [DynamicTypeSize.large, .accessibility3])
    func valueDrawsAsTheTrailingText(size: DynamicTypeSize) throws {
        func render(_ row: some View) throws -> Data {
            let renderer = ImageRenderer(content: row.frame(width: 360).environment(\.dynamicTypeSize, size))
            return try #require(renderer.uiImage?.pngData())
        }
        func byParameter(_ value: String) -> some View {
            VaultRow("Notes", subtitle: "Up to date", value: value, systemImage: "folder") { VaultChevron() }
        }
        let byHand = VaultRow("Notes", subtitle: "Up to date", systemImage: "folder") {
            Text(verbatim: "310 notes")
                .font(.subheadline)
                .foregroundStyle(Color.vaultSecondaryLabel)
            VaultChevron()
        }
        #expect(try render(byParameter("310 notes")) == render(byHand))
        #expect(try render(byParameter("311 notes")) != render(byHand))
    }

    // MARK: Buttons

    @Test("A released button keeps its label, fill and dimming in every state", arguments: kinds)
    func releasedButton(kind: VaultButtonStyle.Kind) {
        let (label, fill): (KeyPath<VaultPalette, Color>, KeyPath<VaultPalette, Color>) = switch kind {
        case .primary: (\.vaultOnAccent, \.vaultAccentProminent)
        case .tinted: (\.vaultAccentText, \.vaultAccentFill)
        case .neutral: (\.vaultLabel, \.vaultNeutralFill)
        case .destructive: (\.statusErrorText, \.statusErrorFill)
        }
        #expect(VaultButtonStyle.fill(of: kind, in: .classic) == fill)
        for (isEnabled, busy) in [(true, false), (false, false), (false, true)] {
            #expect(VaultButtonStyle.label(of: kind, in: .classic, isEnabled: isEnabled, busy: busy) == label)
            for isPressed in [false, true] {
                #expect(
                    VaultButtonStyle.opacity(of: kind, in: .classic, isEnabled: isEnabled, busy: busy, isPressed: isPressed)
                        == VaultButtonStyle.opacity(isEnabled: isEnabled, busy: busy, isPressed: isPressed)
                )
            }
        }
    }

    @Test("In the redesign only the primary button is filled, and only it is dimmed", arguments: kinds)
    func redesignedFill(kind: VaultButtonStyle.Kind) {
        let isPrimary = kind == .primary
        #expect(VaultButtonStyle.fill(of: kind, in: .next) == (isPrimary ? \.vaultAccentProminent : nil))
        func opacity(isEnabled: Bool, busy: Bool = false, isPressed: Bool = false) -> Double {
            VaultButtonStyle.opacity(of: kind, in: .next, isEnabled: isEnabled, busy: busy, isPressed: isPressed)
        }
        #expect(opacity(isEnabled: false) == (isPrimary ? 0.4 : 1))
        #expect(opacity(isEnabled: false, busy: true) == 1)
        #expect(opacity(isEnabled: true, isPressed: true) == 0.7)
        #expect(opacity(isEnabled: true) == 1)
    }

    @Test("In the redesign a button without a fill shows by its color whether it is enabled")
    func redesignedLabels() {
        func label(_ kind: VaultButtonStyle.Kind, isEnabled: Bool = true, busy: Bool = false) -> KeyPath<VaultPalette, Color> {
            VaultButtonStyle.label(of: kind, in: .next, isEnabled: isEnabled, busy: busy)
        }
        #expect(label(.tinted) == \.vaultAccentText)
        #expect(label(.neutral) == \.vaultAccentText)
        #expect(label(.destructive) == \.statusErrorText)
        for kind in Self.kinds {
            #expect(label(kind, isEnabled: false) == (kind == .primary ? \.vaultOnAccent : \.vaultSecondaryLabel))
            #expect(label(kind, isEnabled: false, busy: true) == label(kind))
        }
    }

    @Test("A disabled link is muted in the redesign only")
    func link() {
        #expect(VaultLinkButtonStyle.label(in: .classic, isEnabled: true) == \.vaultAccentText)
        #expect(VaultLinkButtonStyle.label(in: .classic, isEnabled: false) == \.vaultAccentText)
        #expect(VaultLinkButtonStyle.label(in: .next, isEnabled: true) == \.vaultAccentText)
        #expect(VaultLinkButtonStyle.label(in: .next, isEnabled: false) == \.vaultSecondaryLabel)
    }

    @Test("Buttons in a row are stacked in the redesign, and at accessibility sizes in the released look")
    func buttonRow() {
        #expect(!VaultButtonStyle.stacks(in: .classic, isAccessibilitySize: false))
        #expect(VaultButtonStyle.stacks(in: .classic, isAccessibilitySize: true))
        #expect(VaultButtonStyle.stacks(in: .next, isAccessibilitySize: false))
        #expect(VaultButtonStyle.stacks(in: .next, isAccessibilitySize: true))
    }

    // MARK: Contrast

    /// The text the redesigned components place on the page, a surface or a
    /// wash: labels of buttons without a fill, and the text of a notice.
    static let pairs: [RedesignContrastTests.Pair] = {
        let palette = VaultPalette.next
        let grounds = [("page", palette.vaultBackground), ("surface", palette.vaultSurface)]
            + RedesignContrastTests.tones.map { ("\($0) wash", $0.fill(in: palette)) }
        var texts = [("label", palette.vaultLabel)]
        for kind in kinds where VaultButtonStyle.fill(of: kind, in: .next) == nil {
            for isEnabled in [true, false] {
                let label = VaultButtonStyle.label(of: kind, in: .next, isEnabled: isEnabled, busy: false)
                texts.append(("\(kind) button, enabled \(isEnabled),", palette[keyPath: label]))
            }
        }
        return texts.flatMap { text in
            grounds.map { ground in
                RedesignContrastTests.Pair(
                    description: "\(text.0) on the \(ground.0)", foreground: text.1, background: ground.1, floor: 4.8
                )
            }
        }
    }()

    @Test("Text without a fill of its own reaches 4.8:1 on every ground", arguments: pairs, WCAGContrast.Appearance.all)
    func textReachesItsFloor(pair: RedesignContrastTests.Pair, appearance: WCAGContrast.Appearance) {
        let ratio = RedesignContrastTests.ratio(pair, in: appearance)
        #expect(ratio >= pair.floor, "\(pair) in \(appearance): \(ratio)")
    }
}
