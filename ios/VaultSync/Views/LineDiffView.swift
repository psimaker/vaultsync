import SwiftUI

struct LineDiffView: View {
    let original: String
    let conflict: String

    struct DiffLine: Identifiable, Sendable {
        let id = UUID()
        let type: LineType
        let text: String
        
        enum LineType: Sendable {
            case unchanged
            case added
            case removed
        }
    }

    @State private var diffLines: [DiffLine] = []
    @State private var isComputing = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if isComputing {
                switch DesignRevision.current {
                case .classic: ProgressView(L10n.tr("Computing diff…")).padding()
                case .next: ConflictProgress(text: L10n.tr("Computing diff…"))
                }
            } else if ConflictText.wraps(in: .current, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize) {
                // At the accessibility sizes the lines wrap in both looks: a
                // sideways scroller would show only a sliver of each line
                // (#187 review).
                linesColumn
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal) {
                    linesColumn
                        // Size the column to its widest line so every row's
                        // highlight fills the same width (inside a horizontal
                        // ScrollView, maxWidth: .infinity alone clamps to each
                        // line's own width, leaving ragged backgrounds).
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .task(id: original + conflict) {
            await computeDiff()
        }
    }

    private var linesColumn: some View {
        let values = ConflictText.values(in: .current)
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(diffLines) { line in
                HStack(alignment: .top, spacing: values.signSpacing) {
                    Text(linePrefix(for: line.type))
                        .font(.vaultMono(values.line, weight: .semibold))
                        .foregroundStyle(foregroundColor(for: line.type))
                        .accessibilityHidden(true)
                    Text(line.text.isEmpty ? " " : line.text)
                        .font(.vaultMono(values.line))
                        .foregroundStyle(foregroundColor(for: line.type))
                        // A hyphen the system adds would read as a part of the note.
                        .unhyphenated(ExactText.keepsLetters(of: line.text))
                        .systemTypesetting(ExactText.staysWithSystem(line.text))
                }
                .padding(.horizontal, values.lineHorizontalPadding)
                .padding(.vertical, values.lineVerticalPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(backgroundColor(for: line.type))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityDescription(for: line))
            }
        }
        .padding(.all, values.linesPadding)
    }

    private func computeDiff() async {
        isComputing = true
        let orig = self.original
        let conf = self.conflict
        
        let lines = await Task.detached { () -> [DiffLine] in
            let oldLines = orig.components(separatedBy: .newlines)
            let newLines = conf.components(separatedBy: .newlines)
            
            let diff = newLines.difference(from: oldLines)
            var merged: [DiffLine] = []
            
            var oldIdx = 0
            var newIdx = 0
            
            // To build a nice diff, we can do a simple LCS traversal, but Swift's diff gives us removals and insertions.
            // Let's map removals by their offset in the old array, and insertions by their offset in the new array.
            var removals = [Int: String]()
            var insertions = [Int: String]()
            
            for change in diff {
                switch change {
                case let .remove(offset, element, _):
                    removals[offset] = element
                case let .insert(offset, element, _):
                    insertions[offset] = element
                }
            }
            
            while oldIdx < oldLines.count || newIdx < newLines.count {
                if let removed = removals[oldIdx] {
                    merged.append(DiffLine(type: .removed, text: removed))
                    oldIdx += 1
                } else if let inserted = insertions[newIdx] {
                    merged.append(DiffLine(type: .added, text: inserted))
                    newIdx += 1
                } else if oldIdx < oldLines.count && newIdx < newLines.count {
                    merged.append(DiffLine(type: .unchanged, text: oldLines[oldIdx]))
                    oldIdx += 1
                    newIdx += 1
                } else {
                    // Safety break
                    break
                }
            }
            return merged
        }.value
        
        diffLines = lines
        isComputing = false
    }

    // Text-on-wash tokens (#187): the plain status colors on their own
    // wash measured 3.8–4.6:1, short of AA for caption-sized code.
    private func backgroundColor(for type: DiffLine.LineType) -> Color {
        switch type {
        case .unchanged: return Color.clear
        case .added: return Color.statusSuccessFill
        case .removed: return Color.statusErrorFill
        }
    }

    private func foregroundColor(for type: DiffLine.LineType) -> Color {
        switch type {
        case .unchanged: return Color.vaultLabel
        case .added: return Color.statusSuccessText
        case .removed: return Color.statusErrorText
        }
    }

    private func linePrefix(for type: DiffLine.LineType) -> String {
        switch type {
        case .unchanged: return " "
        case .added: return "+"
        case .removed: return "-"
        }
    }

    private func accessibilityDescription(for line: DiffLine) -> String {
        let text = line.text.isEmpty ? L10n.tr("Empty line") : line.text
        switch line.type {
        case .unchanged:
            return L10n.fmt("Unchanged line. %@", text)
        case .added:
            return L10n.fmt("Added line. %@", text)
        case .removed:
            return L10n.fmt("Removed line. %@", text)
        }
    }
}
