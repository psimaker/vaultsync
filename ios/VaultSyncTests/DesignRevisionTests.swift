import SwiftUI
import Testing
@testable import VaultSync

/// The redesign is built beside the released look (decision 114). It is
/// incomplete, so only a Debug build that asks for it may show it.
@Suite("Only a Debug build that asks for the redesign shows it")
struct DesignRevisionTests {
    static let revisions: [DesignRevision] = [.classic, .next]

    @Test(
        "A release build ignores the condition and every request",
        arguments: revisions, [nil, "next", "classic", "unknown", ""]
    )
    func releaseBuildStaysReleased(compiled: DesignRevision, requested: String?) {
        #expect(DesignRevision.resolve(isDebugBuild: false, compiled: compiled, requested: requested) == .classic)
    }

    @Test("A known name decides in a Debug build, whatever it was compiled for", arguments: revisions)
    func debugBuildFollowsAKnownName(compiled: DesignRevision) {
        #expect(DesignRevision.resolve(isDebugBuild: true, compiled: compiled, requested: "next") == .next)
        #expect(DesignRevision.resolve(isDebugBuild: true, compiled: compiled, requested: "classic") == .classic)
    }

    @Test(
        "Without a known name a Debug build shows the revision it was compiled for",
        arguments: revisions, [nil, "unknown", ""]
    )
    func debugBuildFallsBackToItsOwn(compiled: DesignRevision, requested: String?) {
        #expect(DesignRevision.resolve(isDebugBuild: true, compiled: compiled, requested: requested) == compiled)
    }

    @Test("Without the condition and the launch argument a process shows the released look")
    func defaultIsTheReleasedLook() {
        #expect(DesignRevision.current == .classic)
    }

    /// The palette's defaults are the released values, so a token that the
    /// redesign does not set would keep its released color unnoticed.
    @Test("The redesign replaces the value of every token")
    func redesignReplacesEveryToken() throws {
        let next = Dictionary(uniqueKeysWithValues: Self.colors(of: .next))
        #expect(next.count == 28)
        for (name, released) in Self.colors(of: .classic) {
            let redesigned = try #require(next[name])
            let changed = try WCAGContrast.Appearance.all.contains {
                try ReleasedThemeColorsTests.read(released, in: $0) != ReleasedThemeColorsTests.read(redesigned, in: $0)
            }
            #expect(changed, "\(name) keeps its released value")
        }
    }

    private static func colors(of palette: VaultPalette) -> [(String, Color)] {
        Mirror(reflecting: palette).children.compactMap { child in
            guard let name = child.label, let color = child.value as? Color else { return nil }
            return (name, color)
        }
    }

    @Test("A transfer takes the info tone in the redesign and the accent tone in the released look")
    func syncingTone() {
        #expect(SyncStatus.syncing.tone(in: .classic) == .accent)
        #expect(SyncStatus.syncing.tone(in: .next) == .info)
    }

    @Test("A paused status takes the inactive tone in the redesign and the neutral tone in the released look")
    func pausedTone() {
        #expect(SyncStatus.paused.tone(in: .classic) == .neutral)
        #expect(SyncStatus.paused.tone(in: .next) == .inactive)
        let palette = VaultPalette.next
        #expect(VaultTone.inactive.tint(in: palette) == palette.statusInactive)
        #expect(VaultTone.inactive.fill(in: palette) == palette.vaultNeutralFill)
        #expect(VaultTone.inactive.text(in: palette) == palette.statusInactiveText)
    }

    @Test("Every other status keeps its tone", arguments: SyncStatus.allCases.filter { ![.syncing, .paused].contains($0) })
    func otherTones(status: SyncStatus) {
        #expect(status.tone(in: .next) == status.tone(in: .classic))
    }
}

/// The rules the redesign's palette keeps (decision 115).
@Suite("The redesign's colors clear their contrast floors in every appearance")
struct RedesignContrastTests {
    struct Pair: CustomStringConvertible, Sendable {
        let description: String
        let foreground: Color
        let background: Color
        /// 4.8:1 for text; 3:1 for glyphs (WCAG 1.4.11).
        let floor: Double
    }

    static let tones: [VaultTone] = [.neutral, .accent, .success, .starting, .attention, .error, .info, .inactive]

    static let pairs: [Pair] = {
        let palette = VaultPalette.next
        var pairs = tones.flatMap { tone in
            let wash = tone.fill(in: palette)
            return [
                Pair(description: "\(tone) text on its wash", foreground: tone.text(in: palette), background: wash, floor: 4.8),
                Pair(description: "secondary label on the \(tone) wash", foreground: palette.vaultSecondaryLabel, background: wash, floor: 4.8),
                Pair(description: "\(tone) glyph on its wash", foreground: tone.tint(in: palette), background: wash, floor: 3),
            ]
        }
        for (ground, background) in [("page", palette.vaultBackground), ("surface", palette.vaultSurface)] {
            pairs += [
                Pair(description: "label on the \(ground)", foreground: palette.vaultLabel, background: background, floor: 4.8),
                Pair(description: "secondary label on the \(ground)", foreground: palette.vaultSecondaryLabel, background: background, floor: 4.8),
                Pair(description: "accent text on the \(ground)", foreground: palette.vaultAccentText, background: background, floor: 4.8),
            ]
            // The status line stands on the page and on a surface, not on a wash.
            pairs += tones.map { tone in
                Pair(description: "\(tone) text on the \(ground)", foreground: tone.text(in: palette), background: background, floor: 4.8)
            }
        }
        return pairs + [
            Pair(description: "text on the primary fill", foreground: palette.vaultOnAccent, background: palette.vaultAccentProminent, floor: 4.8),
        ]
    }()

    static func ratio(_ pair: Pair, in appearance: WCAGContrast.Appearance) -> Double {
        WCAGContrast.ratio(.token(pair.foreground), on: .token(pair.background), in: appearance)
    }

    @Test("Each pair reaches its floor", arguments: pairs, WCAGContrast.Appearance.all)
    func pairReachesItsFloor(pair: Pair, appearance: WCAGContrast.Appearance) {
        let ratio = Self.ratio(pair, in: appearance)
        #expect(ratio >= pair.floor, "\(pair) in \(appearance): \(ratio)")
    }

    @Test("Increase Contrast lowers no pair", arguments: pairs, [false, true])
    func increaseContrastLowersNoPair(pair: Pair, dark: Bool) {
        let standard = Self.ratio(pair, in: .init(dark: dark, increasedContrast: false))
        let increased = Self.ratio(pair, in: .init(dark: dark, increasedContrast: true))
        #expect(increased >= standard, "\(pair), dark \(dark): \(standard) to \(increased)")
    }

    @Test("Every wash is opaque", arguments: tones, WCAGContrast.Appearance.all)
    func washIsOpaque(tone: VaultTone, appearance: WCAGContrast.Appearance) {
        #expect(WCAGContrast.resolve(.token(tone.fill(in: .next)), in: appearance).alpha == 1)
    }

    /// Read as Display P3, the same numbers would draw a more saturated blue.
    @Test("The values are sRGB")
    func valuesAreSRGB() {
        let accent = WCAGContrast.resolve(
            .token(VaultPalette.next.vaultAccent), in: .init(dark: false, increasedContrast: false)
        )
        #expect([accent.red, accent.green, accent.blue].map { Int(($0 * 255).rounded()) } == [0x33, 0x66, 0xED])
    }
}
