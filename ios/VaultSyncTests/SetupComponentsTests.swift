import SwiftUI
import Testing
@testable import VaultSync

/// What the setup screens' shared pieces choose in each design revision
/// (decision 114).
@Suite("Each design revision has its own form for the setup screens' pieces")
struct SetupComponentsTests {
    @Test("The released frame lies on a surface, with a hairline and the accent when active")
    func releasedFrame() {
        #expect(VaultFieldFrame.frame(in: .classic, isActive: false)
            == VaultFieldFrame(ground: \.vaultSurface, line: \.vaultHairline, lineWidth: 1.5, radius: 14))
        #expect(VaultFieldFrame.frame(in: .classic, isActive: true)
            == VaultFieldFrame(ground: \.vaultSurface, line: \.vaultAccent, lineWidth: 1.5, radius: 14))
    }

    @Test("The redesigned frame lies on the page, and an active one is wider as well as in the accent")
    func redesignedFrame() {
        #expect(VaultFieldFrame.frame(in: .next, isActive: false)
            == VaultFieldFrame(ground: \.vaultBackground, line: \.vaultSecondaryLabel, lineWidth: 1, radius: 12))
        #expect(VaultFieldFrame.frame(in: .next, isActive: true)
            == VaultFieldFrame(ground: \.vaultBackground, line: \.vaultAccentText, lineWidth: 2, radius: 12))
    }

    @Test("The redesigned frame's line shows on its ground", arguments: [false, true], WCAGContrast.Appearance.all)
    func frameContrast(isActive: Bool, appearance: WCAGContrast.Appearance) {
        let palette = VaultPalette.next, frame = VaultFieldFrame.frame(in: .next, isActive: isActive)
        let ratio = WCAGContrast.ratio(
            .token(palette[keyPath: frame.line]), on: .token(palette[keyPath: frame.ground]), in: appearance
        )
        #expect(ratio >= 3, "active \(isActive) in \(appearance): \(ratio)")
    }

    @Test("A released notice is never a hint; a redesigned one is unless the user has to act", arguments: RedesignContrastTests.tones)
    func notice(tone: VaultTone) {
        #expect(!SetupNotice.isHint(tone, in: .classic))
        #expect(SetupNotice.isHint(tone, in: .next) == ![.attention, .error].contains(tone))
    }

    @Test("A released title keeps its style; a redesigned one is a page title, one style less at the accessibility sizes")
    func title() {
        for released in [Font.TextStyle.title, .largeTitle] {
            #expect(SetupTitle.style(in: .classic, released: released, isAccessibilitySize: false) == released)
            #expect(SetupTitle.style(in: .classic, released: released, isAccessibilitySize: true) == released)
            #expect(SetupTitle.style(in: .next, released: released, isAccessibilitySize: false) == .largeTitle)
            #expect(SetupTitle.style(in: .next, released: released, isAccessibilitySize: true) == .title)
        }
    }

    @Test("A row leaves its glyph out only in the redesign at the accessibility sizes")
    func rowGlyph() {
        for isAccessibilitySize in [false, true] {
            #expect(SetupRowGlyph.symbol("folder", in: .classic, isAccessibilitySize: isAccessibilitySize) == "folder")
        }
        #expect(SetupRowGlyph.symbol("folder", in: .next, isAccessibilitySize: false) == "folder")
        #expect(SetupRowGlyph.symbol("folder", in: .next, isAccessibilitySize: true) == nil)
    }

    @Test("The component gallery shows every piece")
    func inTheGallery() throws {
        let source = try ComponentGalleryTests.source("Views/SetupComponents.swift")
        let gallery = try ComponentGalleryTests.source("App/ComponentGallerySetup.swift")
        let views = source.matches(of: /(?m)^struct (\w+)(?:<.+>)?: View \{/).map { String($0.1) }
        let modifiers = source.matches(of: /(?m)^    func (vault\w+)/).map { String($0.1) }
        #expect(views.contains("SetupNotice") && modifiers.contains("vaultField"))
        for view in views {
            #expect(gallery.contains(try Regex("\\b\(view)( \\{|\\()")), "\(view) is not in the gallery")
        }
        for modifier in modifiers {
            #expect(gallery.contains(".\(modifier)("), "\(modifier) is not in the gallery")
        }
    }
}
