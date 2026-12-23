import SwiftUI
import Testing
import UIKit
@testable import VaultSync

/// Pins every color of the released look in the four appearances. While a
/// second set of values exists beside it (decision 114), this table is what
/// keeps a change to the tokens from altering a release build.
@Suite("The released colors keep their values")
struct ReleasedThemeColorsTests {
    struct Token: CustomStringConvertible, Sendable {
        let name: String
        let color: Color
        /// Display-P3 channels from 0 to 255 and alpha, in the order of
        /// `WCAGContrast.Appearance.all`: light, dark, then both with
        /// Increase Contrast.
        let values: [String]

        init(_ name: String, _ color: Color, _ values: String...) {
            self.name = name
            self.color = color
            self.values = values
        }

        var description: String { name }
    }

    static let tokens: [Token] = [
        Token("vaultAccent", .vaultAccent,
              "0 137 123 1.0", "38 196 176 1.0", "0 110 99 1.0", "74 222 202 1.0"),
        Token("vaultAccentFill", .vaultAccentFill,
              "0 137 123 0.12", "38 196 176 0.2", "0 137 123 0.12", "38 196 176 0.2"),
        Token("vaultHairline", .vaultHairline,
              "38 50 56 0.12", "176 190 197 0.16", "38 50 56 0.12", "176 190 197 0.16"),
        Token("vaultBackground", .vaultBackground,
              "245 247 247 1.0", "15 20 22 1.0", "245 247 247 1.0", "15 20 22 1.0"),
        Token("vaultSurface", .vaultSurface,
              "255 255 255 1.0", "23 29 32 1.0", "255 255 255 1.0", "23 29 32 1.0"),
        Token("vaultLabel", .vaultLabel,
              "27 35 38 1.0", "232 237 239 1.0", "0 0 0 1.0", "255 255 255 1.0"),
        Token("vaultSecondaryLabel", .vaultSecondaryLabel,
              "91 107 114 1.0", "152 169 176 1.0", "60 72 78 1.0", "190 203 209 1.0"),
        Token("vaultNeutralFill", .vaultNeutralFill,
              "38 50 56 0.06", "176 190 197 0.1", "38 50 56 0.06", "176 190 197 0.1"),
        Token("vaultAccentText", .vaultAccentText,
              "0 110 99 1.0", "38 196 176 1.0", "0 88 79 1.0", "74 222 202 1.0"),
        Token("vaultAccentProminent", .vaultAccentProminent,
              "0 128 115 1.0", "38 196 176 1.0", "0 110 99 1.0", "74 222 202 1.0"),
        Token("vaultOnAccent", .vaultOnAccent,
              "255 255 255 1.0", "7 33 29 1.0", "255 255 255 1.0", "7 33 29 1.0"),
        Token("statusSuccess", .statusSuccess,
              "26 120 78 1.0", "52 199 127 1.0", "17 95 60 1.0", "94 222 158 1.0"),
        Token("statusSyncing", .statusSyncing,
              "0 137 123 1.0", "38 196 176 1.0", "0 110 99 1.0", "74 222 202 1.0"),
        Token("statusStarting", .statusStarting,
              "78 124 168 1.0", "127 168 208 1.0", "50 92 133 1.0", "162 197 235 1.0"),
        Token("statusAttention", .statusAttention,
              "160 100 0 1.0", "242 169 59 1.0", "122 76 0 1.0", "255 193 101 1.0"),
        Token("statusError", .statusError,
              "210 69 59 1.0", "232 92 82 1.0", "166 42 34 1.0", "255 128 118 1.0"),
        Token("statusInfo", .statusInfo,
              "78 111 181 1.0", "110 143 216 1.0", "52 82 148 1.0", "150 178 240 1.0"),
        Token("statusSuccessFill", .statusSuccessFill,
              "26 120 78 0.12", "52 199 127 0.18", "26 120 78 0.12", "52 199 127 0.18"),
        Token("statusStartingFill", .statusStartingFill,
              "78 124 168 0.12", "127 168 208 0.18", "78 124 168 0.12", "127 168 208 0.18"),
        Token("statusAttentionFill", .statusAttentionFill,
              "160 100 0 0.12", "242 169 59 0.18", "160 100 0 0.12", "242 169 59 0.18"),
        Token("statusErrorFill", .statusErrorFill,
              "210 69 59 0.12", "232 92 82 0.18", "210 69 59 0.12", "232 92 82 0.18"),
        Token("statusInfoFill", .statusInfoFill,
              "78 111 181 0.12", "110 143 216 0.18", "78 111 181 0.12", "110 143 216 0.18"),
        Token("statusSuccessText", .statusSuccessText,
              "17 95 60 1.0", "52 199 127 1.0", "12 78 48 1.0", "94 222 158 1.0"),
        Token("statusStartingText", .statusStartingText,
              "50 92 133 1.0", "127 168 208 1.0", "38 74 110 1.0", "162 197 235 1.0"),
        Token("statusAttentionText", .statusAttentionText,
              "122 76 0 1.0", "242 169 59 1.0", "100 62 0 1.0", "255 193 101 1.0"),
        Token("statusErrorText", .statusErrorText,
              "166 42 34 1.0", "255 128 118 1.0", "140 32 26 1.0", "255 152 143 1.0"),
        Token("statusInfoText", .statusInfoText,
              "52 82 148 1.0", "150 178 240 1.0", "40 66 128 1.0", "178 200 248 1.0"),
    ]

    /// The color as drawn in that appearance, in the form of the table. Read
    /// in Display P3, the space the tokens are written in, a change of one
    /// channel by one always shows; in sRGB it can fall below any tolerance.
    static func read(_ color: Color, in appearance: WCAGContrast.Appearance) throws -> String {
        let resolved = ThemeColorReader.uiColor(
            color, dark: appearance.dark, increasedContrast: appearance.increasedContrast
        )
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let converted = try #require(resolved.cgColor.converted(to: space, intent: .defaultIntent, options: nil))
        let components = try #require(converted.components)
        try #require(components.count == 4)
        let channels = components.prefix(3).map { String(Int(($0 * 255).rounded())) }
        let alpha = (Double(components[3]) * 100).rounded() / 100
        return (channels + [String(alpha)]).joined(separator: " ")
    }

    static func pinned(_ name: String, in appearance: WCAGContrast.Appearance) throws -> String {
        let token = try #require(tokens.first { $0.name == name })
        let index = try #require(WCAGContrast.Appearance.all.firstIndex {
            $0.dark == appearance.dark && $0.increasedContrast == appearance.increasedContrast
        })
        return token.values[index]
    }

    @Test("Each token resolves to its pinned value", arguments: tokens, WCAGContrast.Appearance.all)
    func tokenKeepsItsValue(token: Token, appearance: WCAGContrast.Appearance) throws {
        let value = try Self.read(token.color, in: appearance)
        #expect(value == (try Self.pinned(token.name, in: appearance)), "\(token.name) in \(appearance)")
    }

    /// Not in the table: its value is the system's and may change with iOS.
    @Test("The inactive status is the system's secondary color")
    func inactiveIsTheSystemsSecondary() {
        #expect(Color.statusInactive == Color.secondary)
    }

    struct Tone: Sendable {
        let tone: VaultTone
        let tint: String
        let fill: String
        let text: String
    }

    static let tones: [Tone] = [
        Tone(tone: .neutral, tint: "vaultSecondaryLabel", fill: "vaultNeutralFill", text: "vaultLabel"),
        Tone(tone: .accent, tint: "vaultAccent", fill: "vaultAccentFill", text: "vaultAccentText"),
        Tone(tone: .success, tint: "statusSuccess", fill: "statusSuccessFill", text: "statusSuccessText"),
        Tone(tone: .starting, tint: "statusStarting", fill: "statusStartingFill", text: "statusStartingText"),
        Tone(tone: .attention, tint: "statusAttention", fill: "statusAttentionFill", text: "statusAttentionText"),
        Tone(tone: .error, tint: "statusError", fill: "statusErrorFill", text: "statusErrorText"),
        Tone(tone: .info, tint: "statusInfo", fill: "statusInfoFill", text: "statusInfoText"),
    ]

    @Test("Each tone keeps its glyph, wash and text color", arguments: tones, WCAGContrast.Appearance.all)
    func toneKeepsItsColors(expected: Tone, appearance: WCAGContrast.Appearance) throws {
        let tone = expected.tone
        for (color, name) in [(tone.tint, expected.tint), (tone.fill, expected.fill), (tone.text, expected.text)] {
            let value = try Self.read(color, in: appearance)
            #expect(value == (try Self.pinned(name, in: appearance)), "\(tone) \(name) in \(appearance)")
        }
    }

    @Test("Each status keeps its tone and its glyph color", arguments: WCAGContrast.Appearance.all)
    func statusKeepsItsColors(appearance: WCAGContrast.Appearance) throws {
        let expected: [(SyncStatus, VaultTone, String)] = [
            (.synced, .success, "statusSuccess"),
            (.syncing, .accent, "vaultAccent"),
            (.starting, .starting, "statusStarting"),
            (.attention, .attention, "statusAttention"),
            (.error, .error, "statusError"),
        ]
        for (status, tone, name) in expected {
            #expect(status.tone == tone, "\(status)")
            let value = try Self.read(status.tint, in: appearance)
            #expect(value == (try Self.pinned(name, in: appearance)), "\(status) in \(appearance)")
        }
        #expect(SyncStatus.paused.tone == .neutral)
        #expect(SyncStatus.paused.tint == Color.secondary)
    }
}
