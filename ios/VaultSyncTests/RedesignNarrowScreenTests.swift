import Foundation
import SwiftUI
import Testing
@testable import VaultSync

/// The redesign's margins leave less of a line than the released look had
/// (decision 114). The narrowest iPhone screen is 375 pt wide; with Display
/// Zoom, or in a window on an iPad, a page can be 320 pt wide.
@Suite("The redesign fits on the narrowest screens")
struct RedesignNarrowScreenTests {
    static func column(of screen: CGFloat) -> CGFloat {
        screen - 2 * VaultLayoutValues.next.gutter
    }

    // MARK: The code of a Hub

    /// The words a Hub makes its codes from.
    static func codeWords() throws -> [String] {
        let list = ComponentGalleryTests.appDirectory
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("hub/pairing/code.go")
        let source = try String(contentsOf: list, encoding: .utf8)
        let start = try #require(source.range(of: "var wordList = [256]string{"))
        let end = try #require(source.range(of: "\n}", range: start.upperBound..<source.endIndex))
        return source[start.upperBound..<end.lowerBound].matches(of: /"([a-z]+)"/).map { $0.1.uppercased() }
    }

    @Test("No word of a Hub's code is longer than the fields allow for")
    func longestCodeWord() throws {
        let words = try Self.codeWords()
        #expect(words.count == 256)
        #expect(words.map(\.count).max() == HubCodeLine.longestWord)
    }

    @Test("Where the code stands in one line, each field holds its longest text and a point more", arguments: DynamicTypeSize.allCases)
    func codeLine(size: DynamicTypeSize) throws {
        let needed = try #require(Self.codeWords().map { HubCodeLine.wordWidth($0, at: size) }.max())
        for screen in stride(from: CGFloat(320), through: 440, by: 1) {
            let column = Self.column(of: screen)
            guard let line = HubCodeLine.line(in: .next, at: size, width: column) else { continue }
            let fields = column - line.numberWidth - 2 * HubCodeLine.dashWidth(at: size) - 4 * line.spacing
            #expect(needed + 1 <= fields / 2 - 2 * line.inset + 0.001, "\(screen) pt")
            #expect(HubCodeLine.wordWidth("42", at: size) + 1 <= line.numberWidth - 2 * line.inset, "\(screen) pt")
            #expect(line.numberWidth >= VaultMetrics.compactButtonHeight, "\(screen) pt")
        }
    }

    @Test("The code is one line at the default text size on an iPhone's own width, and its fields stand below each other where a line has no room")
    func codeArrangement() {
        #expect(HubCodeLine.line(in: .next, at: .large, width: Self.column(of: 375)) != nil)
        #expect(HubCodeLine.line(in: .next, at: .large, width: Self.column(of: 402))?.numberWidth == 84)
        #expect(HubCodeLine.line(in: .next, at: .large, width: Self.column(of: 320)) == nil)
        #expect(HubCodeLine.line(in: .next, at: .xxxLarge, width: Self.column(of: 375)) == nil)
        #expect(HubCodeLine.line(in: .next, at: .accessibility1, width: Self.column(of: 1024)) == nil)
    }

    @Test("The released line keeps its measures at every width", arguments: DynamicTypeSize.allCases)
    func releasedCodeLine(size: DynamicTypeSize) {
        for width: CGFloat? in [nil, 335, 362] {
            #expect(HubCodeLine.line(in: .classic, at: size, width: width)
                == (size.isAccessibilitySize ? nil : HubCodeLine(spacing: 8, inset: 8, numberWidth: 84)))
        }
    }

    // MARK: A command's option in a sentence

    /// At 375 pt a German line ended "den passenden --", the next one began "doctor".
    @Test("No line ends inside a command's option")
    @MainActor func commandOption() {
        func height(_ text: String, width: CGFloat) -> CGFloat {
            UIHostingController(rootView: Text(verbatim: text).font(.callout))
                .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
        }
        let text = "passenden --doctor Befehl"
        // Room for "passenden --" and for "doctor Befehl", not for "--doctor Befehl".
        let two = UIHostingController(rootView: Text(verbatim: "doctor Befehl").font(.callout))
            .sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)).width + 2
        #expect(height(text.keepingOptionsWhole(in: .next), width: two) > height(text, width: two))
        #expect(text.keepingOptionsWhole(in: .next).replacingOccurrences(of: "\u{2060}", with: "") == text)
        #expect(text.keepingOptionsWhole(in: .classic) == text)
    }

    // MARK: The Device ID

    /// At 375 pt a line ended inside ZC6LQW3, and German put a hyphen there.
    @Test("A Device ID has no hyphen but its own, whatever the language", arguments: ["en", "de", "es", "zh-Hans"])
    @MainActor func deviceID(language: String) throws {
        let id = MonoField.whole("T2MXH7R-WQ4ZLK9-D3NPC6V-8YBGJ5S-K7FRX2Q-HM9VTD4-ZC6LQW3-P5NJB8R")
        func render(in language: String, width: CGFloat) throws -> Data {
            let text = id.typesettingLanguage(Locale.Language(identifier: language))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: width, alignment: .leading)
            return try #require(ImageRenderer(content: text).uiImage?.pngData())
        }
        for width in stride(from: CGFloat(250), through: 330, by: 10) {
            #expect(try render(in: language, width: width) == render(in: "zxx", width: width), "\(width) pt")
        }
    }
}
