import Foundation
import Testing
import UIKit

/// A bar cuts its title off, or leaves it out, when the title and its two
/// buttons need more than the screen's width. No build and no other test
/// shows that, so these measure the words.
@Suite("Texts fit on their screens in every language (#669)")
struct Issue669TextFitTests {

    struct Sheet: CustomTestStringConvertible {
        let view: String
        /// What the sheet itself leaves free of the screen's width on iOS 27.
        let inset: CGFloat
        var testDescription: String { view }
    }

    static let sheets = [
        // Half a screen high, so it stands 8 pt inside the screen's edges.
        Sheet(view: "AddDeviceSheet", inset: 16),
        Sheet(view: "ShareTargetPickerView", inset: 0),
    ]
    static let languages = ["en", "de", "es", "zh-Hans"]

    /// The narrowest iPhone the app runs on.
    private static let screen: CGFloat = 375
    /// iOS 27 needs more than iOS 18: 20 pt at each edge of the bar, 24 pt
    /// inside each button, 16 pt on each side of the title.
    private static let spacing: CGFloat = 2 * (20 + 24 + 16)

    @Test("The bar shows its whole title beside its two buttons on the narrowest iPhone (#669)", arguments: sheets, languages)
    func theBarHoldsItsWords(sheet: Sheet, language: String) throws {
        let source = try ComponentGalleryTests.source("Views/\(sheet.view).swift")
        let title = try #require(source.firstMatch(of: /\.navigationTitle\((?:L10n\.tr\()?"([^"]+)"/)).1
        let toolbar = try #require(source.range(of: ".toolbar {"))
        let buttons = source[toolbar.upperBound...].matches(of: /Button\((?:L10n\.tr\()?"([^"]+)"/).prefix(2).map(\.1)
        try #require(buttons.count == 2)

        let table = try TestSupport.localizedStrings(language)
        let words = try [buttons[0], title, buttons[1]].map { try #require(table[String($0)], "\(language) has no text for \($0)") }
        let needed = words.map(Self.width).reduce(Self.spacing + sheet.inset, +)
        #expect(needed <= Self.screen, "\(language): the bar of \(sheet.view) needs \(Int(needed)) of \(Int(Self.screen)) pt for \(words)")
    }

    /// The plan selection is not part of #669; its savings tag is #395.
    private static let planSelection: Set = ["Save %d%%", "Loading plans…"]

    @Test("In German no line breaks between a number and its percent sign, or before the dots that end a text (#669)")
    func germanKeepsSignsWithTheirWords() throws {
        let table = try TestSupport.localizedStrings("de")
        #expect(table["(%d%%)"] == "(%d\u{A0}%%)")
        for (key, text) in table where !Self.planSelection.contains(key) {
            #expect(!text.contains(/(?:\d|%(?:\d+\$)?(?:d|ld|lld|@)) (?:%%|%(?![\w@]))/), "ordinary space before the percent sign: \(key)")
            #expect(!text.hasSuffix(" …"), "ordinary space before the final dots: \(key)")
        }
    }

    @Test("The German file writes a no-break space as its escape, so that it can be seen (#669)")
    func theNoBreakSpaceIsWrittenAsItsEscape() throws {
        let file = try ComponentGalleryTests.source("de.lproj/Localizable.strings")
        let hasEscape = file.contains("\\U00A0"), hasCharacter = file.contains("\u{A0}")
        #expect(hasEscape && !hasCharacter)
    }

    /// Both a bar's title and its bold button are semibold at 17 pt; a plain button is narrower.
    private static func width(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]).width
    }
}
