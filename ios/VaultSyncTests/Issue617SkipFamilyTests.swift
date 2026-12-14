import Foundation
import Testing
@testable import VaultSync

/// Sync Filters shows the two lines a skip wrote as one entry (#617): the
/// lines the bridge builds, which only the bridge recognises, byte for byte,
/// and the lines VaultSync 3.0.1 and older wrote. An entry is removed as the
/// exact lines that were read.
@Suite("Sync Filters reads a skip's lines (#617)")
struct Issue617SkipFamilyTests {
    private static let first = #"/Plan \[1\].md"#
    private static let second = #"/Plan \[1\].sync-conflict-*.md"#

    /// Stands in for the bridge: it recognises one first line.
    private static func pairFor(_ line: String) -> SkipFilterPair? {
        line == first ? SkipFilterPair(path: "Plan [1].md", copiesLine: second) : nil
    }

    @Test("A skip's two lines are one entry, shown by the note's path, in either order")
    func pairIsOneEntry() {
        for lines in [["kept-rule", Self.first, Self.second], [Self.second, "kept-rule", Self.first]] {
            let entries = SkipFamilyGrouping.group(customLines: lines, pairFor: Self.pairFor)
            #expect(entries.count == 2)
            let pair = entries.first { $0.hasConflictGlob }
            #expect(pair?.original == "Plan [1].md")
            #expect(pair?.underlyingLines == [Self.first, Self.second])
            #expect(entries.contains { $0.original == "kept-rule" && $0.underlyingLines == ["kept-rule"] })
        }
    }

    @Test("A first line without its second line is a line of its own")
    func firstLineAlone() {
        let entries = SkipFamilyGrouping.group(customLines: [Self.first, "kept-rule"], pairFor: Self.pairFor)
        #expect(entries.map(\.underlyingLines) == [[Self.first], ["kept-rule"]])
    }

    @Test("The second line is found by its bytes, never by Unicode equivalence")
    func secondLineByBytes() {
        let composed = "/Caf" + String(UnicodeScalar(0xE9)!) + ".sync-conflict-*.md"
        let decomposed = "/Cafe" + String(UnicodeScalar(0x301)!) + ".sync-conflict-*.md"
        let firstLine = "/Caf" + String(UnicodeScalar(0xE9)!) + ".md"
        let pairFor: (String) -> SkipFilterPair? = { line in
            line == firstLine ? SkipFilterPair(path: "Cafe.md", copiesLine: composed) : nil
        }
        let entries = SkipFamilyGrouping.group(customLines: [firstLine, decomposed], pairFor: pairFor)
        #expect(entries.count == 2)
        #expect(entries.allSatisfy { !$0.hasConflictGlob })
        #expect(entries.flatMap(\.underlyingLines).map { Array($0.utf8) } == [Array(firstLine.utf8), Array(decomposed.utf8)])
    }

    @Test("Lines VaultSync 3.0.1 and older wrote stay one entry and are removed as they were read")
    func legacyPair() {
        let entries = SkipFamilyGrouping.group(customLines: ["Personal/diary.md", "Personal/diary.sync-conflict-*"], pairFor: { _ in nil })
        #expect(entries.count == 1)
        #expect(entries.first?.original == "Personal/diary.md")
        #expect(entries.first?.underlyingLines == ["Personal/diary.md", "Personal/diary.sync-conflict-*"])
    }

    @Test("The bridge recognises the first line it writes, and no other line")
    func bridgeRecognisesItsOwnLine() {
        #expect(SyncBridgeService.skipFilterPair(forLine: Self.first) == SkipFilterPair(path: "Plan [1].md", copiesLine: Self.second))
        for line in ["Plan [1].md", Self.second, "/Plan [1].md", "Plan.md", "Plan.sync-conflict-*", ""] {
            #expect(SyncBridgeService.skipFilterPair(forLine: line) == nil, "\(line)")
        }
        let entries = SkipFamilyGrouping.group(customLines: ["kept-rule", Self.first, Self.second])
        #expect(entries.map(\.original) == ["kept-rule", "Plan [1].md"])
    }

    @Test("A refusal of the skip's lines is read from the bridge's whole text only, and says nothing changed")
    func refusalsAndTheirText() {
        let cases: [(String, ConflictLabels.Refusal, String)] = [
            (SyncBridgeService.skipFilterNameRefusal, .filterCannotNameNote,
             "The note's name can't be written as a sync filter, so it was not skipped, and the conflict copies on this iPhone were kept."),
            (SyncBridgeService.skipFilterParseRefusal, .filtersDoNotLoad,
             "The sync filters can't be read, so the note was not skipped, and the conflict copies on this iPhone were kept. Check them in Sync Filters."),
            (SyncBridgeService.skipFilterKeepsRefusal, .filterKeepsNote,
             "A sync filter keeps the note or its conflict copies syncing, so the note was not skipped, and the conflict copies on this iPhone were kept. Check them in Sync Filters."),
            (SyncBridgeService.skipFilterWiderRefusal, .filterTooWide,
             "A filter for this note would also stop other files from syncing, so it was not skipped, and the conflict copies on this iPhone were kept."),
            (SyncBridgeService.skipFilterNotInForceRefusal, .filterNotConfirmed,
             "The new sync filter could not be confirmed, so the note was not skipped, and the conflict copies on this iPhone were kept. Try again when the vault is syncing."),
        ]
        for (answer, refusal, message) in cases {
            #expect(ConflictLabels.Refusal(bridgeAnswer: answer) == refusal)
            #expect(ConflictLabels.Refusal(bridgeAnswer: answer + ": Plan.md") == nil)
            let result = SyncthingManager.skipResult(bridgeError: answer, removed: 0)
            #expect(result.refusal == refusal)
            #expect(ConflictLabels.skipOutcome(error: result.error, refusal: result.refusal, removed: 0, originalPath: "Plan.md")
                == .refused(.init(title: "Nothing Changed", message: message), then: .reload))
        }
    }
}
