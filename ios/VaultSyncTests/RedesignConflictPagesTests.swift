import SwiftUI
import Testing
@testable import VaultSync

/// Which button a conflict's page fills, and how it sets a version's text, in
/// both looks (decision 114).
@Suite("The conflict page fills the choice that discards nothing")
struct RedesignConflictPagesTests {
    typealias Choice = ConflictLabels.Choice
    typealias Kind = VaultButtonStyle.Kind

    static let pages: [ConflictPage] = [
        .loading, .failed("x"), .comparison(note: "a", copy: "b"), .tooLarge(bytes: 2), .noteMissing(copy: "b"),
        .noteMissingCopyTooLarge(bytes: 2),
    ]

    private func kinds(on page: ConflictPage, in revision: DesignRevision) -> [Kind] {
        page.choices.map { ConflictButtons.kind(of: $0, among: page.choices, in: revision) }
    }

    @Test("Every page keeps the style of each button", arguments: [DesignRevision.classic, .next])
    func styles(revision: DesignRevision) {
        #expect(kinds(on: .comparison(note: "a", copy: "b"), in: revision) == [.primary, .neutral, .neutral])
        #expect(kinds(on: .tooLarge(bytes: 2), in: revision) == [.primary, .neutral, .neutral])
        #expect(kinds(on: .noteMissing(copy: "b"), in: revision) == [.primary, .destructive])
        #expect(kinds(on: .noteMissingCopyTooLarge(bytes: 2), in: revision) == [.primary])
        #expect(kinds(on: .loading, in: revision).isEmpty)
        #expect(kinds(on: .failed("x"), in: revision).isEmpty)
    }

    @Test("In the redesign one button has a fill: Keep Both, or Restore Note without a note", arguments: pages)
    func oneFill(page: ConflictPage) {
        let filled = page.choices.filter {
            VaultButtonStyle.fill(of: ConflictButtons.kind(of: $0, among: page.choices, in: .next), in: .next) != nil
        }
        let expected: [Choice] = switch page {
        case .comparison, .tooLarge: [.keepBoth]
        case .noteMissing, .noteMissingCopyTooLarge: [.restoreNote]
        case .loading, .failed: []
        }
        #expect(filled == expected)
    }

    @Test("Only the leading choice is filled, also if a page offered every choice")
    func leadingChoice() {
        #expect(ConflictButtons.leading(of: Choice.allCases) == .keepBoth)
        #expect(ConflictButtons.leading(of: [.keepCopy, .restoreNote]) == .restoreNote)
        #expect(ConflictButtons.leading(of: [.keepNote, .keepCopy, .deleteCopy]) == nil)
        #expect(ConflictButtons.kind(of: .restoreNote, among: Choice.allCases, in: .next) == .tinted)
        #expect(ConflictButtons.kind(of: .restoreNote, among: Choice.allCases, in: .classic) == .primary)
    }

    @Test("Neither version looks safer than the other", arguments: pages, [DesignRevision.classic, .next])
    func equalWeight(page: ConflictPage, revision: DesignRevision) {
        #expect(ConflictButtons.kind(of: .keepNote, among: page.choices, in: revision)
            == ConflictButtons.kind(of: .keepCopy, among: page.choices, in: revision))
    }

    @Test("The two versions' buttons stand side by side only where the redesign has little height")
    func pairArrangement() {
        typealias Pair = ConflictVersionChoices<EmptyView>
        for isCompactHeight in [false, true] {
            for isAccessibilitySize in [false, true] {
                #expect(!Pair.standSideBySide(in: .classic, isCompactHeight: isCompactHeight, isAccessibilitySize: isAccessibilitySize))
                #expect(Pair.standSideBySide(in: .next, isCompactHeight: isCompactHeight, isAccessibilitySize: isAccessibilitySize)
                    == (isCompactHeight && !isAccessibilitySize))
            }
        }
    }

    @Test("On a wide screen the redesign's buttons are as wide as the text, the released ones as before")
    func barWidth() {
        #expect(ConflictBarGround.maxWidth(in: .classic) == 640)
        #expect(ConflictBarGround.maxWidth(in: .next) - 2 * VaultLayoutValues.next.gutter == VaultLayoutValues.next.readableWidth)
    }

    @Test("The redesign wraps the lines of a version at every text size")
    func wrapping() {
        #expect(!ConflictText.wraps(in: .classic, isAccessibilitySize: false))
        #expect(ConflictText.wraps(in: .classic, isAccessibilitySize: true))
        #expect(ConflictText.wraps(in: .next, isAccessibilitySize: false))
        #expect(ConflictText.wraps(in: .next, isAccessibilitySize: true))
    }
}
