import Foundation
import Testing

/// One tap on a list row runs every button in it that has no style of its own,
/// and follows the row's link. No unit test sees a tap, so these read the source
/// of the two diagnostics pages.
@Suite("One tap runs one action in Controlled Diagnostics (#663)")
struct Issue663DiagnosticsTapTests {

    /// The members that draw a pairing: one list row with all its actions.
    private static let pairingRow: Set = [
        "pairingRow", "preparedPairingAction", "pendingCancellationActions", "activeActions", "namespaceAction",
    ]

    @Test("The row of a pairing gives its buttons a style of their own (#663)")
    func thePairingRowStylesItsButtons() throws {
        let lines = try Self.source()
        let start = try #require(lines.firstIndex { $0.contains("func pairingRow(") })
        let end = try #require(lines[start...].firstIndex(of: "    }"))
        let stackEnd = try #require(lines[start..<end].lastIndex(of: "        }"))
        #expect(lines[(stackEnd + 1)..<end].contains("        .buttonStyle(PairingActionStyle())"))
    }

    @Test("No other row of the two pages holds a button beside something else (#663)")
    func everyOtherButtonIsARowOfItsOwn() throws {
        var inPairingRow = 0, inOwnRow = 0
        for control in Self.controls(in: try Self.source()) {
            if Self.pairingRow.contains(control.member) {
                inPairingRow += 1
            } else {
                inOwnRow += 1
                #expect(!control.isInStack, "\(control.line) in \(control.member) shares its row")
            }
        }
        // A scan that finds nothing would pass: both kinds must have been read.
        #expect(inPairingRow >= 17 && inOwnRow >= 7, "read \(inPairingRow) and \(inOwnRow) buttons")
    }

    private static func source() throws -> [String] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("VaultSync/Views/ControlledDiagnosticsView.swift")
        return try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
    }

    /// Every button and link outside an alert, with the member of its view it
    /// stands in and whether a stack surrounds it there.
    private static func controls(in lines: [String]) -> [(line: String, member: String, isInStack: Bool)] {
        var found: [(line: String, member: String, isInStack: Bool)] = []
        var open: [String] = [], member = ""
        for line in lines.map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.hasPrefix("//") {
            // A signature may take several lines, so the name is read before its brace.
            if open.count == 1, let name = line.firstMatch(of: #/(?:func|var) (\w+)/#) { member = String(name.1) }
            if line.contains(#/(?:^|\s)(?:Button[ (]|NavigationLink)/#), !open.contains(where: { $0.contains(".alert(") }) {
                found.append((line, member, (open + [line]).contains { $0.contains("Stack") }))
            }
            for character in line {
                if character == "{" { open.append(line) }
                if character == "}" { _ = open.popLast() }
            }
        }
        return found
    }
}
