import CoreGraphics
import Testing
@testable import VaultSync

/// Pins every spacing, radius and minimum size of the released look, as
/// `ReleasedThemeColorsTests` pins its colors (decision 114).
@Suite("The released layout values keep their size")
struct ReleasedLayoutValuesTests {
    struct Value: CustomStringConvertible, Sendable {
        let description: String
        let value: CGFloat
        let released: CGFloat

        init(_ name: String, _ value: CGFloat, _ released: CGFloat) {
            description = name
            self.value = value
            self.released = released
        }
    }

    static let values: [Value] = [
        Value("VaultSpacing.xxs", VaultSpacing.xxs, 2),
        Value("VaultSpacing.xs", VaultSpacing.xs, 4),
        Value("VaultSpacing.s", VaultSpacing.s, 8),
        Value("VaultSpacing.m", VaultSpacing.m, 12),
        Value("VaultSpacing.l", VaultSpacing.l, 16),
        Value("VaultSpacing.gutter", VaultSpacing.gutter, 20),
        Value("VaultSpacing.xl", VaultSpacing.xl, 24),
        Value("VaultRadius.control", VaultRadius.control, 12),
        Value("VaultRadius.button", VaultRadius.button, 14),
        Value("VaultRadius.card", VaultRadius.card, 16),
        Value("VaultRadius.hero", VaultRadius.hero, 28),
        Value("VaultMetrics.rowMinHeight", VaultMetrics.rowMinHeight, 60),
        Value("VaultMetrics.buttonHeight", VaultMetrics.buttonHeight, 50),
        Value("VaultMetrics.compactButtonHeight", VaultMetrics.compactButtonHeight, 44),
        Value("VaultMetrics.heroIconSize", VaultMetrics.heroIconSize, 44),
        Value("VaultMetrics.statusDotSize", VaultMetrics.statusDotSize, 10),
        Value("VaultMetrics.readableWidth", VaultMetrics.readableWidth, 640),
    ]

    @Test("Each value keeps its released size", arguments: values)
    func valueKeepsItsSize(value: Value) {
        #expect(value.value == value.released, "\(value)")
    }

    @Test("Every value of the three scales is in the table")
    func tableIsComplete() throws {
        let theme = try ComponentGalleryTests.source("Resources/Theme.swift")
        for scale in ["VaultSpacing", "VaultRadius", "VaultMetrics"] {
            let start = try #require(theme.range(of: "enum \(scale) {"))
            let body = theme[start.upperBound...].prefix { $0 != "}" }
            let names = body.matches(of: /static let (\w+)/).map { "\(scale).\($0.1)" }
            #expect(names == Self.values.map(\.description).filter { $0.hasPrefix(scale + ".") })
        }
    }
}
