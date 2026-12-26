import Foundation
import SwiftUI
import Testing
@testable import VaultSync

/// What the redesign's margins leave of a 375 pt wide iPhone, the narrowest
/// the app runs on, is less than the released look had (decision 114).
@Suite("The redesign fits on the narrowest iPhone")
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

    @Test("Where the code stands in one line, each field holds its longest text", arguments: [375, 390, 402, 440], DynamicTypeSize.allCases)
    func codeLine(screen: CGFloat, size: DynamicTypeSize) throws {
        let column = Self.column(of: screen)
        guard let line = HubCodeLine.line(in: .next, at: size, width: column) else { return }
        let fields = column - line.numberWidth - 2 * HubCodeLine.dashWidth(at: size) - 4 * line.spacing
        for word in try Self.codeWords() {
            let needed = HubCodeLine.wordWidth(word, at: size)
            #expect(needed <= fields / 2 - 2 * line.inset, "\(word) at \(size) on \(screen) pt")
        }
        #expect(HubCodeLine.wordWidth("42", at: size) <= line.numberWidth - 2 * line.inset)
        #expect(line.numberWidth >= VaultMetrics.compactButtonHeight)
    }

    @Test("At the default text size the code is one line on every iPhone, and its fields stand below each other where the text is too large")
    func codeArrangement() {
        #expect(HubCodeLine.line(in: .next, at: .large, width: Self.column(of: 375)) != nil)
        #expect(HubCodeLine.line(in: .next, at: .large, width: Self.column(of: 402))?.numberWidth == 84)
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
}
