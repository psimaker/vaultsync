import SwiftUI
import Testing
import UIKit
@testable import VaultSync

/// What the status components choose in each design revision (decision 114).
@Suite("Each design revision has its own form for a status")
struct RedesignStatusComponentTests {
    @Test("The end of a row shows a dot in the released look and the status's mark in the redesign", arguments: SyncStatus.allCases)
    func rowStatus(status: SyncStatus) {
        #expect(StatusDot.form(of: status, in: .classic) == .dot)
        #expect(StatusDot.form(of: status, in: .next) == .mark(status.mark))
    }

    @Test("Without a status the released row keeps its dot and the redesigned one shows no mark")
    func rowWithoutAStatus() {
        #expect(StatusDot.form(of: nil, in: .classic) == .dot)
        #expect(StatusDot.form(of: nil, in: .next) == .nothing)
    }

    @Test("A chip takes its tone's text color; a neutral one is muted in the redesign only", arguments: RedesignContrastTests.tones)
    func chipColor(tone: VaultTone) {
        let released = VaultPalette.classic, redesigned = VaultPalette.next
        #expect(StatusChip.color(of: tone, in: .classic, palette: released) == tone.text(in: released))
        let expected = tone == .neutral ? redesigned.vaultSecondaryLabel : tone.text(in: redesigned)
        #expect(StatusChip.color(of: tone, in: .next, palette: redesigned) == expected)
    }

    @Test("A hero draws the status's mark where its caller names the glyph for a round well", arguments: SyncStatus.allCases)
    func heroMark(status: SyncStatus) {
        #expect(VaultHeroHeader.glyph(for: status.wellSymbolName, busy: false) == .mark(status.mark))
    }

    @Test("A hero keeps a symbol of its own, and a spinner replaces either while it is busy")
    func heroSymbol() {
        let own = "antenna.radiowaves.left.and.right"
        #expect(VaultHeroHeader.glyph(for: own, busy: false) == .symbol(own))
        #expect(VaultHeroHeader.glyph(for: own, busy: true) == .spinner)
        #expect(VaultHeroHeader.glyph(for: SyncStatus.synced.wellSymbolName, busy: true) == .spinner)
    }

    @Test("An urgent action card lies on its wash; any other on a card, or on the page in the redesign", arguments: SyncStatus.allCases)
    func actionCardGround(status: SyncStatus) {
        let isUrgent = status == .attention || status == .error
        #expect(ActionCard.ground(for: status, in: .classic) == (isUrgent ? .wash : .card))
        #expect(ActionCard.ground(for: status, in: .next) == (isUrgent ? .wash : .page))
    }

    /// The released forms a table cannot pin: each one is drawn next to a copy
    /// of it and has to match to the pixel.
    @MainActor
    @Test("A released chip and a released dot keep their form", arguments: [DynamicTypeSize.large, .accessibility3])
    func releasedForms(size: DynamicTypeSize) throws {
        func render(_ view: some View) throws -> Data {
            let renderer = ImageRenderer(content: view.environment(\.dynamicTypeSize, size))
            return try #require(renderer.uiImage?.pngData())
        }
        let chip = HStack(spacing: 4) {
            Image(systemName: "folder")
            Text(verbatim: "2 vaults")
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(VaultPalette.classic.statusInfoText)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(VaultPalette.classic.statusInfoFill, in: Capsule())
        #expect(try render(StatusChip(text: "2 vaults", tone: .info, systemImage: "folder")) == render(chip))
        #expect(try render(StatusChip(text: "3 vaults", tone: .info, systemImage: "folder")) != render(chip))

        let dot = Circle().fill(VaultPalette.classic.statusSuccess).frame(width: 10, height: 10)
        #expect(try render(StatusDot(status: .synced)) == render(dot))
        #expect(try render(StatusDot(status: .error)) != render(dot))
    }

    // MARK: Contrast

    /// A chip without a capsule stands directly on what lies below it: the
    /// page, a surface, or the wash of a card, which need not be its own.
    static let chipPairs: [RedesignContrastTests.Pair] = {
        let palette = VaultPalette.next
        let grounds = [("page", palette.vaultBackground), ("surface", palette.vaultSurface)]
            + RedesignContrastTests.tones.map { ("\($0) wash", $0.fill(in: palette)) }
        return RedesignContrastTests.tones.flatMap { tone in
            grounds.map { ground in
                RedesignContrastTests.Pair(
                    description: "\(tone) chip on the \(ground.0)",
                    foreground: StatusChip.color(of: tone, in: .next, palette: palette),
                    background: ground.1,
                    floor: 4.8
                )
            }
        }
    }()

    @Test("A chip's text reaches 4.8:1 on every ground", arguments: chipPairs, WCAGContrast.Appearance.all)
    func chipReachesItsFloor(pair: RedesignContrastTests.Pair, appearance: WCAGContrast.Appearance) {
        let ratio = RedesignContrastTests.ratio(pair, in: appearance)
        #expect(ratio >= pair.floor, "\(pair) in \(appearance): \(ratio)")
    }
}
