import SwiftUI

// Marks and the status line. This file uses nothing but `Theme.swift`, so the
// widget can compile it too, and it looks the same in both design revisions.

// MARK: - Marks

/// The line marks that stand beside a word. They are drawn in code because an
/// image would not follow the text size.
enum VaultMark: String, CaseIterable, Sendable {
    case note
    case check
    case arrows
    case hourglass
    case triangle
    case octagon
    case bars

    enum Drawing: Equatable, Sendable {
        /// Center lines on a grid of 24 by 24 units, for `VaultMarkShape`.
        case lines(Path)
        case symbol(String)
    }

    var drawing: Drawing {
        switch self {
        case .note: .lines(Self.noteLines)
        case .check: .lines(Self.checkLines)
        case .arrows: .lines(Self.arrowLines)
        case .hourglass: .symbol("hourglass")
        case .triangle: .lines(Self.triangleLines)
        case .octagon: .symbol("xmark.octagon")
        case .bars: .lines(Self.barLines)
        }
    }

    private static let noteLines = Path { path in
        path.move(to: CGPoint(x: 7, y: 2.5))
        path.addLine(to: CGPoint(x: 17, y: 2.5))
        path.addQuadCurve(to: CGPoint(x: 20, y: 5.5), control: CGPoint(x: 20, y: 2.5))
        path.addLine(to: CGPoint(x: 20, y: 18.5))
        path.addQuadCurve(to: CGPoint(x: 17, y: 21.5), control: CGPoint(x: 20, y: 21.5))
        path.addLine(to: CGPoint(x: 7, y: 21.5))
        path.addQuadCurve(to: CGPoint(x: 4, y: 18.5), control: CGPoint(x: 4, y: 21.5))
        path.addLine(to: CGPoint(x: 4, y: 5.5))
        path.addQuadCurve(to: CGPoint(x: 7, y: 2.5), control: CGPoint(x: 4, y: 2.5))
        path.closeSubpath()
        path.addPolyline((8, 9), (16, 9))
        path.addPolyline((8, 13.5), (13, 13.5))
    }

    private static let checkLines = Path { path in
        path.addEllipse(in: CGRect(x: 2, y: 2, width: 20, height: 20))
        path.addPolyline((7, 12), (11, 16), (17, 9))
    }

    private static let arrowLines = Path { path in
        path.addPolyline((3, 7), (20, 7))
        path.addPolyline((16, 3), (20, 7), (16, 11))
        path.addPolyline((21, 17), (4, 17))
        path.addPolyline((8, 13), (4, 17), (8, 21))
    }

    private static let triangleLines = Path { path in
        path.addPolyline((12, 2), (23, 21), (1, 21))
        path.closeSubpath()
        path.addPolyline((12, 9), (12, 13))
        path.addPolyline((12, 17), (12, 17.1))
    }

    private static let barLines = Path { path in
        path.addPolyline((8, 5), (8, 19))
        path.addPolyline((16, 5), (16, 19))
    }
}

private extension Path {
    mutating func addPolyline(_ points: (x: CGFloat, y: CGFloat)...) {
        addLines(points.map { CGPoint(x: $0.x, y: $0.y) })
    }
}

/// Draws center lines as strokes with round ends, 1.85 units wide on the
/// 24-unit grid, so the stroke grows with the mark.
struct VaultMarkShape: Shape {
    static let grid: CGFloat = 24
    static let lineWidth: CGFloat = 1.85

    let lines: Path

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / Self.grid
        let origin = CGPoint(x: rect.midX - Self.grid / 2 * scale, y: rect.midY - Self.grid / 2 * scale)
        // Stroked last: a transform of a stroked path leaves its line width as it was.
        return lines
            .applying(CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: scale, y: scale))
            .strokedPath(StrokeStyle(lineWidth: Self.lineWidth * scale, lineCap: .round, lineJoin: .round))
    }
}

/// A mark in the current foreground style. It is hidden from VoiceOver, so a
/// word always has to stand beside it.
struct VaultMarkView: View {
    let mark: VaultMark
    @ScaledMetric private var side: CGFloat

    /// `side` is the size at the default text size; it grows with `style`, the
    /// text style of the word beside the mark.
    init(_ mark: VaultMark, side: CGFloat = 24, relativeTo style: Font.TextStyle = .body) {
        self.mark = mark
        _side = ScaledMetric(wrappedValue: side, relativeTo: style)
    }

    var body: some View {
        Group {
            switch mark.drawing {
            case .lines(let lines):
                VaultMarkShape(lines: lines)
            case .symbol(let name):
                // At this size a regular symbol has the outer diameter and
                // the line width of the drawn marks.
                Image(systemName: name)
                    .font(.system(size: side * 0.91))
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

extension SyncStatus {
    /// Each status has a mark of its own, so it can be told without color.
    var mark: VaultMark {
        switch self {
        case .synced: .check
        case .syncing: .arrows
        case .starting: .hourglass
        case .attention: .triangle
        case .error: .octagon
        case .paused: .bars
        }
    }
}

// MARK: - Status line

/// A mark and a word in the tone's text color, with an optional time or short
/// detail under the word. It stands on the page or on a surface, not on a wash.
struct StatusLine: View {
    /// What stands before the word.
    enum Glyph: Equatable, Sendable {
        case mark(VaultMark)
        /// A system symbol, for a line that is not about a sync status.
        case symbol(String)
        case spinner
    }

    let glyph: Glyph
    let text: String
    let tone: VaultTone
    let detail: String?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(glyph: Glyph, text: String, tone: VaultTone, detail: String? = nil) {
        self.glyph = glyph
        self.text = text
        self.tone = tone
        self.detail = detail
    }

    init(mark: VaultMark, text: String, tone: VaultTone, detail: String? = nil) {
        self.init(glyph: .mark(mark), text: text, tone: tone, detail: detail)
    }

    init(status: SyncStatus, detail: String? = nil) {
        self.init(mark: status.mark, text: status.label, tone: status.tone, detail: detail)
    }

    /// What VoiceOver reads for the whole line.
    var spokenText: String {
        [text, detail].compactMap(\.self).joined(separator: ", ")
    }

    /// Beside the glyph a longer word would break at the accessibility sizes,
    /// so the glyph stands above it there, like that of a notice.
    nonisolated static func stacks(at size: DynamicTypeSize) -> Bool {
        size.isAccessibilitySize
    }

    var body: some View {
        let layout = Self.stacks(at: dynamicTypeSize)
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VaultSpacing.xs))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 9))
        layout {
            StatusLineGlyph(glyph: glyph)
                .tint(tone.tint)
                .centeredOnFirstLine()
            VStack(alignment: .leading, spacing: VaultSpacing.s) {
                Text(text)
                    .font(.body.weight(.semibold))
                if let detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(Color.vaultSecondaryLabel)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(tone.text)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(spokenText))
    }
}

/// The glyph of a status line, in a square of the mark's size.
private struct StatusLineGlyph: View {
    let glyph: StatusLine.Glyph
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 24

    var body: some View {
        switch glyph {
        case .mark(let mark):
            VaultMarkView(mark)
        case .symbol(let name):
            // Smaller than the symbols among the marks: they are round, and a
            // wide one has to fit the square too.
            Image(systemName: name)
                .symbolRenderingMode(.monochrome)
                .font(.system(size: side * 0.8))
                .frame(minWidth: side, minHeight: side)
                .accessibilityHidden(true)
        case .spinner:
            ProgressView()
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// Centers a mark on the first line of the text beside it, also when the
    /// text wraps. The stack aligns first baselines; a quarter of the mark's
    /// side is half the cap height of body text.
    func centeredOnFirstLine() -> some View {
        alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + $0.height / 4 }
    }
}
