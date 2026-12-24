import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Design Tokens
//
// Single source of truth for the VaultSync visual language, compiled into BOTH
// the app and the widget target (see project.yml). Because it is shared with the
// widget extension it must NOT reference app-only symbols such as `L10n`; use
// `String(localized:)` for any user-facing text so each target resolves strings
// from its own bundle.
//
// Colors are built as dynamic `UIColor`s so light/dark (and the
// Increase-Contrast accessibility setting) resolve automatically — this retires
// the hand-rolled `colorScheme == .dark ? … : …` opacity math that used to live
// in the views. The released values are Display P3, the redesign's are sRGB.

// MARK: - Design revision

/// The look the design tokens resolve to while the redesign is built beside
/// the released one (decision 114).
enum DesignRevision: String, Sendable {
    /// The released look.
    case classic
    /// The redesign. It is incomplete, so only a Debug build can show it.
    case next

    /// Only a Debug build leaves the released look. A known name in the
    /// request decides; without one the build's own revision applies.
    static func resolve(isDebugBuild: Bool, compiled: DesignRevision, requested: String?) -> DesignRevision {
        guard isDebugBuild else { return .classic }
        return requested.flatMap(DesignRevision.init(rawValue:)) ?? compiled
    }

    #if DEBUG
    #if DESIGN_REVISION_NEXT
    private static let compiled = DesignRevision.next
    #else
    private static let compiled = DesignRevision.classic
    #endif

    /// Decided once per process: by `-design-revision <name>` at launch, else
    /// by the condition `DESIGN_REVISION_NEXT` at compile time. The widget has
    /// only the condition, because no launch argument reaches its process.
    static let current = resolve(
        isDebugBuild: true,
        compiled: compiled,
        requested: UserDefaults.standard.string(forKey: "design-revision")
    )
    #else
    static let current = DesignRevision.classic
    #endif
}

// MARK: - Color construction

#if canImport(UIKit)
/// A Display-P3 color that resolves light/dark and optional increased-contrast
/// variants from the active trait collection. Channels are 0–255 for legibility.
/// The optional alphas produce muted *fills* (icon chips, decorative washes)
/// without per-call-site `colorScheme == .dark ? … : …` opacity math.
private func vaultColor(
    light: (CGFloat, CGFloat, CGFloat),
    dark: (CGFloat, CGFloat, CGFloat),
    lightHC: (CGFloat, CGFloat, CGFloat)? = nil,
    darkHC: (CGFloat, CGFloat, CGFloat)? = nil,
    lightAlpha: CGFloat = 1,
    darkAlpha: CGFloat = 1
) -> Color {
    Color(uiColor: UIColor { traits in
        let highContrast = traits.accessibilityContrast == .high
        let channels: (CGFloat, CGFloat, CGFloat)
        switch (traits.userInterfaceStyle, highContrast) {
        case (.dark, true): channels = darkHC ?? dark
        case (.dark, false): channels = dark
        case (_, true): channels = lightHC ?? light
        default: channels = light
        }
        return UIColor(
            displayP3Red: channels.0 / 255,
            green: channels.1 / 255,
            blue: channels.2 / 255,
            alpha: traits.userInterfaceStyle == .dark ? darkAlpha : lightAlpha
        )
    })
}
#else
private func vaultColor(
    light: (CGFloat, CGFloat, CGFloat),
    dark: (CGFloat, CGFloat, CGFloat),
    lightHC: (CGFloat, CGFloat, CGFloat)? = nil,
    darkHC: (CGFloat, CGFloat, CGFloat)? = nil,
    lightAlpha: CGFloat = 1,
    darkAlpha: CGFloat = 1
) -> Color {
    Color(red: light.0 / 255, green: light.1 / 255, blue: light.2 / 255)
        .opacity(lightAlpha)
}
#endif

/// One role of the redesign's palette: an sRGB hex value for light and one
/// for dark.
private struct SRGBRole: Sendable {
    let light: UInt32
    let dark: UInt32

    #if canImport(UIKit)
    /// The role as a dynamic color. With Increase Contrast it takes the value
    /// of `increasedContrast`, another role, so the palette gains no color.
    func color(increasedContrast: SRGBRole? = nil, alpha: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { traits in
            let role = traits.accessibilityContrast == .high ? (increasedContrast ?? self) : self
            let (red, green, blue) = Self.channels(traits.userInterfaceStyle == .dark ? role.dark : role.light)
            return UIColor(red: red, green: green, blue: blue, alpha: alpha)
        })
    }
    #else
    func color(increasedContrast: SRGBRole? = nil, alpha: CGFloat = 1) -> Color {
        let (red, green, blue) = Self.channels(light)
        return Color(red: red, green: green, blue: blue).opacity(alpha)
    }
    #endif

    private static func channels(_ hex: UInt32) -> (CGFloat, CGFloat, CGFloat) {
        (CGFloat(hex >> 16 & 0xFF) / 255, CGFloat(hex >> 8 & 0xFF) / 255, CGFloat(hex & 0xFF) / 255)
    }
}

// MARK: - Palette

/// The value of every color token in one design revision. The defaults are
/// the released values; `next` replaces every one of them.
struct VaultPalette: Sendable {
    // MARK: Brand palette

    /// The brand teal, for glyphs, fills and outlines: icon wells, toggles,
    /// the selected plan's outline and check mark, "syncing". It measures
    /// 4.4:1 as text on white, so text never uses it — the app's inherited
    /// tint and the `AccentColor` asset are `vaultAccentText` (#208), and a
    /// control whose tint fills a shape (a toggle) names this token itself.
    var vaultAccent = vaultColor(
        light: (0, 137, 123),       // #00897B — the established brand teal, P3-tuned
        dark: (38, 196, 176),       // lifted so it stays vivid on a dark canvas
        lightHC: (0, 110, 99),
        darkHC: (74, 222, 202)
    )

    // Muted fill: retires the hand-rolled `colorScheme == .dark ? 0.22 : 0.14`
    // opacity math the views used to carry.

    /// Brand-accent wash for icon wells, tinted buttons and selected
    /// decorations.
    var vaultAccentFill = vaultColor(
        light: (0, 137, 123), dark: (38, 196, 176),
        lightAlpha: 0.12, darkAlpha: 0.20
    )

    /// Hairline stroke for card borders: slate at low alpha, so the border
    /// carries the palette's cool tint instead of the neutral system separator.
    /// The alphas follow the approved #187 canvas (Direction A).
    var vaultHairline = vaultColor(
        light: (38, 50, 56), dark: (176, 190, 197),
        lightAlpha: 0.12, darkAlpha: 0.16
    )

    // MARK: Surfaces & text (#187)
    //
    // The fresh design's canvas: a cool off-white page, white cards, slate text.
    // Screens built on `VaultPage` use these instead of the system grouped
    // backgrounds so light and dark keep the same slate tint everywhere.

    /// Page background behind cards.
    var vaultBackground = vaultColor(
        light: (245, 247, 247),     // #F5F7F7
        dark: (15, 20, 22)          // #0F1416
    )
    /// Card / row surface.
    var vaultSurface = vaultColor(
        light: (255, 255, 255),
        dark: (23, 29, 32)          // #171D20
    )
    /// Primary text on cards.
    var vaultLabel = vaultColor(
        light: (27, 35, 38),        // #1B2326
        dark: (232, 237, 239),      // #E8EDEF
        lightHC: (0, 0, 0),
        darkHC: (255, 255, 255)
    )
    /// Secondary text (subtitles, captions, section headers). 5.5:1 on white
    /// and 5.1:1 on the page background — the system secondary label measures
    /// 3.4:1 on white, which is why the cards do not use it.
    var vaultSecondaryLabel = vaultColor(
        light: (91, 107, 114),      // #5B6B72
        dark: (152, 169, 176),      // #98A9B0
        lightHC: (60, 72, 78),
        darkHC: (190, 203, 209)
    )
    /// Neutral wash for secondary buttons and icon wells.
    var vaultNeutralFill = vaultColor(
        light: (38, 50, 56), dark: (176, 190, 197),
        lightAlpha: 0.06, darkAlpha: 0.10
    )
    /// Accent-colored TEXT (links, tinted buttons, row actions) and the app's
    /// inherited tint, mirrored in the `AccentColor` asset for system UI the
    /// tint modifier does not reach, such as alert buttons (#208). The brand
    /// teal itself measures 4.32:1 on white — fine for glyphs and fills, short
    /// of WCAG AA for 15–17pt text — so text uses this deeper light variant
    /// (6.2:1 on white, 5.3:1 on `vaultAccentFill`).
    var vaultAccentText = vaultColor(
        light: (0, 110, 99),
        dark: (38, 196, 176),
        lightHC: (0, 88, 79),
        darkHC: (74, 222, 202)
    )
    /// Fill of the primary button. One step deeper than the brand teal in
    /// light so white label text clears 4.5:1 (4.84:1; the brand teal gives
    /// 4.32:1); dark keeps the lifted teal under `vaultOnAccent` text (7.7:1).
    var vaultAccentProminent = vaultColor(
        light: (0, 128, 115),
        dark: (38, 196, 176),
        lightHC: (0, 110, 99),
        darkHC: (74, 222, 202)
    )
    /// Text and glyphs on a `vaultAccentProminent` fill.
    var vaultOnAccent = vaultColor(
        light: (255, 255, 255),
        dark: (7, 33, 29)           // #07211D
    )

    // MARK: Semantic status palette
    //
    // Six pinned meanings, each ALWAYS paired with a symbol + text label by the
    // `SyncStatus` registry so status is never conveyed by color alone.
    //
    // These tokens color body/caption TEXT (not just glyphs), so the light values
    // must clear WCAG 4.5:1 on white; each token also carries lightHC/darkHC
    // variants so the system Increase Contrast setting actually increases
    // contrast (#68). statusSyncing is the glyph color of `syncingTone`;
    // statusInactive is the system secondary color, which adapts on its own.

    /// Idle / all-synced / connected.
    /// Light green is #1A784E (5.47:1 on white) — the previous (46, 158, 107)
    /// measured 3.38:1 and colors the device-count text (#74, same class as
    /// #68's amber). The HC variant deepens to 7.70:1 so Increase Contrast
    /// still increases it.
    var statusSuccess = vaultColor(
        light: (26, 120, 78), dark: (52, 199, 127),
        lightHC: (17, 95, 60), darkHC: (94, 222, 158)
    )
    /// The tone of an active transfer, which also gives `statusSyncing`.
    var syncingTone = VaultTone.accent
    var statusSyncing: Color { syncingTone.tint(in: self) }
    /// Transient "starting/preparing" — a calm blue so it is never mistaken for
    /// an error (today it is wrongly conflated with attention/orange).
    var statusStarting = vaultColor(
        light: (78, 124, 168), dark: (127, 168, 208),
        lightHC: (50, 92, 133), darkHC: (162, 197, 235)
    )
    /// Warning / action-needed (conflicts, pending shares, setup gaps).
    /// Light amber is #A06400 (4.86:1 on white) — the previous (224, 146, 47)
    /// measured 2.52:1 and was used for failure-message text (#68).
    var statusAttention = vaultColor(
        light: (160, 100, 0), dark: (242, 169, 59),
        lightHC: (122, 76, 0), darkHC: (255, 193, 101)
    )
    /// Error / unreachable — reserved for genuine failures.
    var statusError = vaultColor(
        light: (210, 69, 59), dark: (232, 92, 82),
        lightHC: (166, 42, 34), darkHC: (255, 128, 118)
    )
    /// Informational / shared-with — replaces the off-brand system blue used for
    /// "Shared With" checkmarks.
    var statusInfo = vaultColor(
        light: (78, 111, 181), dark: (110, 143, 216),
        lightHC: (52, 82, 148), darkHC: (150, 178, 240)
    )
    /// Paused / offline / inactive.
    var statusInactive = Color.secondary
    /// The tone of "Paused", offline and inactive.
    var pausedTone = VaultTone.neutral

    // MARK: Status washes and text on washes (#187)
    //
    // Chips, tinted cards and the destructive button put status TEXT on that
    // status's own 12–18 % wash. The plain status colors drop to 3.8–4.2:1 there
    // in light mode (and error/info in dark), so text on a wash uses these
    // deeper (light) / brighter (dark) variants; every pair clears 4.8:1, and
    // the HC variants go further for Increase Contrast.

    var statusSuccessFill = vaultColor(
        light: (26, 120, 78), dark: (52, 199, 127),
        lightAlpha: 0.12, darkAlpha: 0.18
    )
    var statusStartingFill = vaultColor(
        light: (78, 124, 168), dark: (127, 168, 208),
        lightAlpha: 0.12, darkAlpha: 0.18
    )
    var statusAttentionFill = vaultColor(
        light: (160, 100, 0), dark: (242, 169, 59),
        lightAlpha: 0.12, darkAlpha: 0.18
    )
    var statusErrorFill = vaultColor(
        light: (210, 69, 59), dark: (232, 92, 82),
        lightAlpha: 0.12, darkAlpha: 0.18
    )
    var statusInfoFill = vaultColor(
        light: (78, 111, 181), dark: (110, 143, 216),
        lightAlpha: 0.12, darkAlpha: 0.18
    )

    var statusSuccessText = vaultColor(
        light: (17, 95, 60), dark: (52, 199, 127),
        lightHC: (12, 78, 48), darkHC: (94, 222, 158)
    )
    var statusStartingText = vaultColor(
        light: (50, 92, 133), dark: (127, 168, 208),
        lightHC: (38, 74, 110), darkHC: (162, 197, 235)
    )
    var statusAttentionText = vaultColor(
        light: (122, 76, 0), dark: (242, 169, 59),
        lightHC: (100, 62, 0), darkHC: (255, 193, 101)
    )
    var statusErrorText = vaultColor(
        light: (166, 42, 34), dark: (255, 128, 118),
        lightHC: (140, 32, 26), darkHC: (255, 152, 143)
    )
    var statusInfoText = vaultColor(
        light: (52, 82, 148), dark: (150, 178, 240),
        lightHC: (40, 66, 128), darkHC: (178, 200, 248)
    )
    /// Text for the inactive status on `vaultNeutralFill`; the released
    /// value is `vaultLabel`'s.
    var statusInactiveText = vaultColor(
        light: (27, 35, 38), dark: (232, 237, 239),
        lightHC: (0, 0, 0), darkHC: (255, 255, 255)
    )
}

extension VaultPalette {
    static let classic = VaultPalette()

    /// The redesign's values: opaque washes, and with Increase Contrast each
    /// color takes a stronger role of the same palette (decision 115).
    static let next: VaultPalette = {
        let page = SRGBRole(light: 0xFFFFFF, dark: 0x13171F)
        let surface = SRGBRole(light: 0xF4F6FA, dark: 0x202733)
        let label = SRGBRole(light: 0x1A2131, dark: 0xF6F8FF)
        let secondaryLabel = SRGBRole(light: 0x576377, dark: 0xB1BDCF)
        let accent = SRGBRole(light: 0x3366ED, dark: 0x88B3FF)
        let accentText = SRGBRole(light: 0x204FCA, dark: 0x96B9FF)
        let action = SRGBRole(light: 0x2257D6, dark: 0x88B3FF)
        let onAction = SRGBRole(light: 0xFFFFFF, dark: 0x1A2131)
        let success = SRGBRole(light: 0x117056, dark: 0x70E2BB)
        let successText = SRGBRole(light: 0x10563F, dark: 0xA1F4D1)
        let successWash = SRGBRole(light: 0xDFF4E6, dark: 0x133F34)
        let attention = SRGBRole(light: 0x985208, dark: 0xF7C266)
        let attentionText = SRGBRole(light: 0x713A05, dark: 0xFFDD97)
        let attentionWash = SRGBRole(light: 0xFFEBC8, dark: 0x4D3415)
        let error = SRGBRole(light: 0xB21D49, dark: 0xFF95A9)
        let errorText = SRGBRole(light: 0x8A1235, dark: 0xFFCED6)
        let errorWash = SRGBRole(light: 0xFFE2E9, dark: 0x591830)
        let info = SRGBRole(light: 0x304FA4, dark: 0x9EBFFF)
        let infoText = SRGBRole(light: 0x203D84, dark: 0xC0D7FF)
        let infoWash = SRGBRole(light: 0xE4EDFF, dark: 0x1F3158)
        let inactive = SRGBRole(light: 0x536075, dark: 0xBCC6D4)
        let inactiveText = SRGBRole(light: 0x42516B, dark: 0xE3E8F3)
        let inactiveWash = SRGBRole(light: 0xEDF1F7, dark: 0x303846)
        let strongestLabel = SRGBRole(light: 0x000000, dark: 0xFFFFFF)
        let strongestAction = SRGBRole(light: accentText.light, dark: infoText.dark)

        return VaultPalette(
            vaultAccent: accent.color(increasedContrast: accentText),
            vaultAccentFill: infoWash.color(),
            vaultHairline: label.color(increasedContrast: strongestLabel, alpha: 0.13),
            vaultBackground: page.color(),
            vaultSurface: surface.color(),
            vaultLabel: label.color(increasedContrast: strongestLabel),
            vaultSecondaryLabel: secondaryLabel.color(increasedContrast: inactiveText),
            vaultNeutralFill: inactiveWash.color(),
            vaultAccentText: accentText.color(increasedContrast: infoText),
            vaultAccentProminent: action.color(increasedContrast: strongestAction),
            vaultOnAccent: onAction.color(),
            statusSuccess: success.color(increasedContrast: successText),
            syncingTone: .info,
            statusStarting: inactive.color(increasedContrast: inactiveText),
            statusAttention: attention.color(increasedContrast: attentionText),
            statusError: error.color(increasedContrast: errorText),
            statusInfo: info.color(increasedContrast: infoText),
            statusInactive: inactive.color(increasedContrast: inactiveText),
            pausedTone: .inactive,
            statusSuccessFill: successWash.color(),
            statusStartingFill: inactiveWash.color(),
            statusAttentionFill: attentionWash.color(),
            statusErrorFill: errorWash.color(),
            statusInfoFill: infoWash.color(),
            statusSuccessText: successText.color(),
            statusStartingText: inactiveText.color(),
            statusAttentionText: attentionText.color(),
            statusErrorText: errorText.color(),
            statusInfoText: infoText.color(),
            statusInactiveText: inactiveText.color()
        )
    }()

    static let current: VaultPalette = switch DesignRevision.current {
    case .classic: .classic
    case .next: .next
    }
}

// MARK: - Color tokens
//
// What views use. Each token is documented at its value in `VaultPalette`.

extension Color {
    static let vaultAccent = VaultPalette.current.vaultAccent
    static let vaultAccentFill = VaultPalette.current.vaultAccentFill
    static let vaultHairline = VaultPalette.current.vaultHairline
    static let vaultBackground = VaultPalette.current.vaultBackground
    static let vaultSurface = VaultPalette.current.vaultSurface
    static let vaultLabel = VaultPalette.current.vaultLabel
    static let vaultSecondaryLabel = VaultPalette.current.vaultSecondaryLabel
    static let vaultNeutralFill = VaultPalette.current.vaultNeutralFill
    static let vaultAccentText = VaultPalette.current.vaultAccentText
    static let vaultAccentProminent = VaultPalette.current.vaultAccentProminent
    static let vaultOnAccent = VaultPalette.current.vaultOnAccent
    static let statusSuccess = VaultPalette.current.statusSuccess
    static let statusSyncing = VaultPalette.current.statusSyncing
    static let statusStarting = VaultPalette.current.statusStarting
    static let statusAttention = VaultPalette.current.statusAttention
    static let statusError = VaultPalette.current.statusError
    static let statusInfo = VaultPalette.current.statusInfo
    static let statusInactive = VaultPalette.current.statusInactive
    static let statusSuccessFill = VaultPalette.current.statusSuccessFill
    static let statusStartingFill = VaultPalette.current.statusStartingFill
    static let statusAttentionFill = VaultPalette.current.statusAttentionFill
    static let statusErrorFill = VaultPalette.current.statusErrorFill
    static let statusInfoFill = VaultPalette.current.statusInfoFill
    static let statusSuccessText = VaultPalette.current.statusSuccessText
    static let statusStartingText = VaultPalette.current.statusStartingText
    static let statusAttentionText = VaultPalette.current.statusAttentionText
    static let statusErrorText = VaultPalette.current.statusErrorText
    static let statusInfoText = VaultPalette.current.statusInfoText
    static let statusInactiveText = VaultPalette.current.statusInactiveText
}

// MARK: - Typography

extension Font {
    /// Monospaced rendering for genuine machine strings — Device IDs, paths,
    /// `.stignore` globs, file contents. One call site to change instead of the
    /// `.system(_, design: .monospaced)` literals that were scattered per view.
    static func vaultMono(_ style: Font.TextStyle = .footnote, weight: Font.Weight = .regular) -> Font {
        .system(style, design: .monospaced).weight(weight)
    }

    // The #187 type scale. All Dynamic Type text styles, so every size grows
    // with the user's setting: 34 large title (navigation), 22 hero, 17 row
    // title and button, 15 body copy, 13 subtitles / chips / section headers.

    /// Title of the status hero card.
    static let vaultHeroTitle = Font.title2.weight(.bold)
    /// Header above a card group.
    static let vaultSectionHeader = DesignRevision.current == .classic
        ? Font.footnote.weight(.semibold)
        : Font.title3.weight(.bold)
    /// Chip and pill text.
    static let vaultChip = Font.footnote.weight(.semibold)
    /// Button labels.
    static let vaultButton = Font.body.weight(DesignRevision.current == .classic ? .semibold : .medium)
}

// MARK: - Tones (#187)

/// The color role of a chip, tinted card, icon well or button: which glyph
/// color, which wash, and which text-on-wash color belong together, so no
/// call site can pair a wash with a text color that fails contrast on it.
/// Status views map through `SyncStatus.tone`; everything else (an accent
/// "Background Sync active" chip, a neutral vault count) picks a tone directly.
enum VaultTone: Sendable {
    case neutral
    case accent
    case success
    case starting
    case attention
    case error
    case info
    /// Only the redesign uses it.
    case inactive

    /// Glyphs and dots.
    var tint: Color { tint(in: .current) }

    /// The tone's wash.
    var fill: Color { fill(in: .current) }

    /// Text placed on `fill`.
    var text: Color { text(in: .current) }

    func tint(in palette: VaultPalette) -> Color {
        switch self {
        case .neutral: return palette.vaultSecondaryLabel
        case .accent: return palette.vaultAccent
        case .success: return palette.statusSuccess
        case .starting: return palette.statusStarting
        case .attention: return palette.statusAttention
        case .error: return palette.statusError
        case .info: return palette.statusInfo
        case .inactive: return palette.statusInactive
        }
    }

    func fill(in palette: VaultPalette) -> Color {
        switch self {
        case .neutral: return palette.vaultNeutralFill
        case .accent: return palette.vaultAccentFill
        case .success: return palette.statusSuccessFill
        case .starting: return palette.statusStartingFill
        case .attention: return palette.statusAttentionFill
        case .error: return palette.statusErrorFill
        case .info: return palette.statusInfoFill
        case .inactive: return palette.vaultNeutralFill
        }
    }

    func text(in palette: VaultPalette) -> Color {
        switch self {
        case .neutral: return palette.vaultLabel
        case .accent: return palette.vaultAccentText
        case .success: return palette.statusSuccessText
        case .starting: return palette.statusStartingText
        case .attention: return palette.statusAttentionText
        case .error: return palette.statusErrorText
        case .info: return palette.statusInfoText
        case .inactive: return palette.statusInactiveText
        }
    }
}

// MARK: - Spacing & radius scale

/// The layout values that differ between the design revisions. The defaults
/// are the released values.
struct VaultLayoutValues: Sendable {
    /// Page side margin and hero-card padding (#187 canvas).
    var gutter: CGFloat = 20
    /// List-row minimum height inside a card.
    var rowMinHeight: CGFloat = 60
    /// Readable column width on iPad; cards never stretch past it.
    var readableWidth: CGFloat = 640

    static let classic = VaultLayoutValues()
    static let next = VaultLayoutValues(gutter: 24, rowMinHeight: 55, readableWidth: 680)

    static let current: VaultLayoutValues = switch DesignRevision.current {
    case .classic: .classic
    case .next: .next
    }
}

/// 8pt soft grid. Replaces the 14-value padding literal soup.
enum VaultSpacing {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let gutter = VaultLayoutValues.current.gutter
    static let xl: CGFloat = 24
}

/// Continuous corner radii. Replaces the 8/10/11/12/14/22/24/28 spread.
enum VaultRadius {
    static let control: CGFloat = 12
    static let button: CGFloat = 14
    static let card: CGFloat = 16
    static let hero: CGFloat = 28
}

/// Minimum sizes of the #187 components. Minimums, not fixed heights: every
/// one of them grows with Dynamic Type.
enum VaultMetrics {
    static let rowMinHeight = VaultLayoutValues.current.rowMinHeight
    /// Full-width primary / secondary button.
    static let buttonHeight: CGFloat = 50
    /// Compact button (inline actions) — still the 44pt touch minimum.
    static let compactButtonHeight: CGFloat = 44
    /// Round status well in the hero card.
    static let heroIconSize: CGFloat = 44
    /// Status dot at the end of a row.
    static let statusDotSize: CGFloat = 10
    static let readableWidth = VaultLayoutValues.current.readableWidth
}

// MARK: - Sync status registry
//
// One canonical status type keyed by genuine sync state. Maps to a symbol, a
// semantic color, and a localized label. The widget decodes its stringly-typed
// snapshot through `fromWire(_:)` so an unknown value maps to `.attention`
// (NEVER silently to "all good"), closing the documented widget-lies bug.

enum SyncStatus: String, Sendable, CaseIterable {
    case synced
    case syncing
    case starting
    case attention
    case error
    case paused

    /// Decode the app↔widget wire-format status string. Unknown → `.attention`.
    static func fromWire(_ raw: String) -> SyncStatus {
        switch raw.lowercased() {
        case "idle", "synced", "ok": return .synced
        case "syncing", "scanning": return .syncing
        case "starting", "preparing": return .starting
        case "attention", "warning", "warn": return .attention
        case "error", "failed": return .error
        case "paused", "inactive", "offline": return .paused
        default: return .attention
        }
    }

    /// Stable wire string for persisting into the shared snapshot.
    var wireValue: String { rawValue }

    var symbolName: String {
        switch self {
        case .synced: return "checkmark.circle.fill"
        case .syncing: return "arrow.triangle.2.circlepath"
        case .starting: return "hourglass"
        case .attention: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        case .paused: return "pause.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .synced: return .statusSuccess
        case .syncing: return .statusSyncing
        case .starting: return .statusStarting
        case .attention: return .statusAttention
        case .error: return .statusError
        case .paused: return .statusInactive
        }
    }

    /// Color role of this status for chips, wells and tinted cards.
    var tone: VaultTone { tone(in: .current) }

    func tone(in palette: VaultPalette) -> VaultTone {
        switch self {
        case .synced: return .success
        case .syncing: return palette.syncingTone
        case .starting: return .starting
        case .attention: return .attention
        case .error: return .error
        case .paused: return palette.pausedTone
        }
    }

    /// The status's own wash — hero icon well, chips, tinted cards.
    var fill: Color { tone.fill }

    /// Text color for the status ON its `fill` (chips, pills) — see the
    /// "text on washes" tokens for why this is not `tint`.
    var textOnFill: Color { tone.text }

    /// Bare glyph for a round status well (the hero card), where the
    /// `.circle.fill` variants of `symbolName` would draw a circle in a circle.
    var wellSymbolName: String {
        switch self {
        case .synced: return "checkmark"
        case .syncing: return "arrow.triangle.2.circlepath"
        case .starting: return "hourglass"
        case .attention: return "exclamationmark"
        case .error: return "xmark"
        case .paused: return "pause.fill"
        }
    }

    /// Localized one-word/short label. Resolved from each target's own bundle.
    var label: String {
        switch self {
        case .synced: return String(localized: "All Synced")
        case .syncing: return String(localized: "Syncing")
        case .starting: return String(localized: "Starting")
        case .attention: return String(localized: "Needs Attention")
        case .error: return String(localized: "Sync Error")
        case .paused: return String(localized: "Paused")
        }
    }

    /// True for states that should draw the user's attention (used for ordering
    /// and for animating the symbol).
    var isUrgent: Bool { self == .attention || self == .error }
}
