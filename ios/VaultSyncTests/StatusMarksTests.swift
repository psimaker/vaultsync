import SwiftUI
import Testing
import UIKit
@testable import VaultSync

/// A status has to be readable without its color: on a tinted Home Screen, in
/// grayscale, and by someone who does not tell red from green.
@Suite("Every sync status has a mark of its own")
struct StatusMarksTests {
    @Test("No two statuses share a shape")
    func statusesDifferByShape() {
        for (index, status) in SyncStatus.allCases.enumerated() {
            for other in SyncStatus.allCases.dropFirst(index + 1) {
                #expect(status.mark.drawing != other.mark.drawing, "\(status) and \(other)")
            }
        }
    }

    @Test("Every symbol exists on this system", arguments: VaultMark.allCases)
    func symbolExists(mark: VaultMark) {
        guard case .symbol(let name) = mark.drawing else { return }
        #expect(UIImage(systemName: name) != nil)
    }

    @Test("A drawn mark fills its square and stays inside it", arguments: VaultMark.allCases)
    func drawnMarkFitsItsSquare(mark: VaultMark) {
        guard case .lines(let lines) = mark.drawing else { return }
        let square = CGRect(x: 0, y: 0, width: 24, height: 24)
        let bounds = VaultMarkShape(lines: lines).path(in: square).boundingRect
        #expect(square.contains(bounds), "\(bounds)")
        #expect(max(bounds.width, bounds.height) > 15, "\(bounds)")
    }

    @Test("A drawn mark and its stroke grow with the frame, centered", arguments: VaultMark.allCases)
    func drawnMarkScalesWithItsFrame(mark: VaultMark) {
        guard case .lines(let lines) = mark.drawing else { return }
        let shape = VaultMarkShape(lines: lines)
        let small = shape.path(in: CGRect(x: 0, y: 0, width: 24, height: 24)).boundingRect
        let large = shape.path(in: CGRect(x: 10, y: 0, width: 120, height: 72)).boundingRect
        let expected = CGRect(x: 34 + small.minX * 3, y: small.minY * 3, width: small.width * 3, height: small.height * 3)
        for (value, target) in [
            (large.minX, expected.minX), (large.minY, expected.minY),
            (large.width, expected.width), (large.height, expected.height),
        ] {
            #expect(abs(value - target) < 0.01, "\(large), expected \(expected)")
        }
    }
}

@Suite("The status line")
struct StatusLineTests {
    @Test("A status gives the line its mark, word, and tone", arguments: SyncStatus.allCases)
    func lineOfAStatus(status: SyncStatus) {
        let line = StatusLine(status: status, detail: "9:41")
        #expect(line.glyph == .mark(status.mark))
        #expect(line.text == status.label)
        #expect(line.tone == status.tone)
        #expect(line.detail == "9:41")
    }

    @Test("The mark stands above the word at the accessibility sizes only")
    func markAboveTheWord() {
        #expect(!StatusLine.stacks(at: .xxxLarge))
        #expect(StatusLine.stacks(at: .accessibility1))
        #expect(StatusLine.stacks(at: .accessibility5))
    }

    @Test("VoiceOver reads the word, then the second text")
    func spokenText() {
        #expect(StatusLine(mark: .check, text: "Synced", tone: .success).spokenText == "Synced")
        #expect(StatusLine(mark: .check, text: "Synced", tone: .success, detail: "Today at 9:41").spokenText == "Synced, Today at 9:41")
    }
}
