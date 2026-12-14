import Foundation

// MARK: - Skip Family grouping

/// What the bridge reads from the first of the two lines "Always skip on this
/// iPhone" writes (#617): the note's path, and the second line the skip
/// writes with it.
struct SkipFilterPair: Equatable, Sendable {
    let path: String
    let copiesLine: String
}

/// A logical entry in the Sync Filters "Custom patterns" list: one line, or
/// the two lines a skip wrote for one note.
struct SkipFamilyEntry: Hashable {
    /// What the row shows: the note's path for a skip's two lines, the line
    /// itself otherwise.
    let original: String
    /// The `.stignore` lines this entry stands for, exactly as they were read;
    /// removing the entry removes these lines.
    let underlyingLines: [String]

    /// True for the two lines of a skip, which the row marks
    /// "+ conflict copies".
    var hasConflictGlob: Bool { underlyingLines.count == 2 }
}

enum SkipFamilyGrouping {
    /// Whether `line` is a concrete file path, as the skip of VaultSync 3.0.1
    /// and older wrote: no wildcard (`*`, `?`, `[…]`, `{…}`, `!`) and no trailing
    /// `/`, so that a user's pattern is not paired by coincidence.
    private static func isConcreteFilePathPattern(_ line: String) -> Bool {
        if line.hasSuffix("/") { return false }
        let glob = CharacterSet(charactersIn: "*?[]{}!")
        return line.rangeOfCharacter(from: glob) == nil
    }

    /// Groups `.stignore` custom lines into entries: the bridge's pair (#617,
    /// via `pairFor`) and the older pair `X` + `conflictGlob(X)` each become one
    /// wherever they stand; lines compare by bytes, never by Unicode equivalence.
    static func group(
        customLines: [String],
        pairFor: (String) -> SkipFilterPair? = SyncBridgeService.skipFilterPair(forLine:)
    ) -> [SkipFamilyEntry] {
        var found: [[UInt8]: String] = [:]
        for line in customLines where found[Array(line.utf8)] == nil {
            found[Array(line.utf8)] = line
        }

        // Pre-pass: each first line and the second line it owns, so a pair is
        // found regardless of the order of its lines.
        var pairs: [[UInt8]: (shown: String, second: String)] = [:]
        var owned = Set<[UInt8]>()
        for line in customLines {
            let key = Array(line.utf8)
            guard pairs[key] == nil, !owned.contains(key) else { continue }
            let candidate: (shown: String, second: String)?
            if let pair = pairFor(line) {
                candidate = (pair.path, pair.copiesLine)
            } else if isConcreteFilePathPattern(line) {
                candidate = (line, SyncthingManager.conflictGlob(forOriginalPath: line))
            } else {
                candidate = nil
            }
            guard let candidate else { continue }
            let secondKey = Array(candidate.second.utf8)
            guard secondKey != key, !owned.contains(secondKey), pairs[secondKey] == nil,
                  let second = found[secondKey] else { continue }
            pairs[key] = (candidate.shown, second)
            owned.insert(secondKey)
        }

        var emitted = Set<[UInt8]>()
        var result: [SkipFamilyEntry] = []
        for line in customLines {
            let key = Array(line.utf8)
            // A second line is emitted with its first, never as its own row.
            guard !owned.contains(key), emitted.insert(key).inserted else { continue }
            if let pair = pairs[key] {
                result.append(SkipFamilyEntry(original: pair.shown, underlyingLines: [line, pair.second]))
            } else {
                result.append(SkipFamilyEntry(original: line, underlyingLines: [line]))
            }
        }
        return result
    }
}

enum IgnorePatternInput {
    /// Parse a (possibly multi-line) "Add pattern" field value into individual
    /// `.stignore` patterns: one per line, trimmed. Splitting is on newlines
    /// only — never on spaces — so a pattern that legitimately contains a space
    /// (e.g. `My Notes/`) stays whole. Blank lines and `//` comment lines —
    /// common when a whole `.stignore` block is pasted — are dropped, so a paste
    /// yields the real patterns instead of one unusable single-line blob (#43).
    static func parse(_ raw: String) -> [String] {
        raw.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("//") }
    }
}
