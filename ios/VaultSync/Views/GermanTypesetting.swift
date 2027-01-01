import SwiftUI

/// Before iOS 27 the system can draw a German text with other line breaks than
/// it measured it with. The text then needs a line more than it got, and its
/// last words become "…" (#677). This comes from the hyphens the system sets in
/// German wherever they save room. In every other language of the app it
/// hyphenates only a word that is longer than its line, and draws what it
/// measured.
enum GermanTypesetting {
    /// Whether the app's texts go without the system's hyphens. The setting also
    /// becomes a text's speech language, so it stays off while a reader is on.
    static func leavesOutHyphens(in language: Locale.Language, beforeIOS27: Bool, isReaderOn: Bool) -> Bool {
        beforeIOS27 && !isReaderOn && language.languageCode == .german
    }

    static var isBeforeIOS27: Bool {
        if #available(iOS 27, *) { false } else { true }
    }
}

/// What can read the screen aloud.
struct ScreenReaders: Equatable {
    var voiceOver = false
    var switchControl = false
    var speakScreen = false

    var isOn: Bool { voiceOver || switchControl || speakScreen }
}

extension View {
    /// For the app's root: reaches the texts in its window, sheets and popovers
    /// included. A text with a language of its own keeps that one, and a string key
    /// has its translation's: use `L10n.tr` for a text that can wrap.
    func keepingGermanTextWhole(
        in language: Locale.Language = Locale.Language(identifier: Bundle.main.preferredLocalizations.first ?? "en"),
        beforeIOS27: Bool = GermanTypesetting.isBeforeIOS27
    ) -> some View {
        modifier(WholeGermanText(language: language, beforeIOS27: beforeIOS27))
    }
}

private struct WholeGermanText: ViewModifier {
    let language: Locale.Language
    let beforeIOS27: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @State private var speakScreen = UIAccessibility.isSpeakScreenEnabled

    func body(content: Content) -> some View {
        content
            .background {
                WindowTypesetting(
                    language: language, beforeIOS27: beforeIOS27,
                    readers: ScreenReaders(
                        voiceOver: voiceOver, switchControl: switchControl, speakScreen: speakScreen))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .environment(\.leavesOutHyphens, GermanTypesetting.leavesOutHyphens(
                in: language, beforeIOS27: beforeIOS27, isReaderOn: false))
            .onReceive(NotificationCenter.default.publisher(
                for: UIAccessibility.speakScreenStatusDidChangeNotification
            )) { _ in
                speakScreen = UIAccessibility.isSpeakScreenEnabled
            }
    }
}

/// Sets the language on the window: `typesettingLanguage` on the root view does
/// not reach the texts of a sheet or a popover.
struct WindowTypesetting: UIViewRepresentable {
    let language: Locale.Language
    let beforeIOS27: Bool
    let readers: ScreenReaders

    func makeUIView(context: Context) -> Anchor { Anchor() }

    func updateUIView(_ anchor: Anchor, context: Context) {
        anchor.leavesOutHyphens = GermanTypesetting.leavesOutHyphens(
            in: language, beforeIOS27: beforeIOS27, isReaderOn: readers.isOn)
    }

    final class Anchor: UIView {
        var leavesOutHyphens = false {
            didSet { if leavesOutHyphens != oldValue { apply() } }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        private func apply() {
            guard let window else { return }
            if leavesOutHyphens {
                window.traitOverrides.typesettingLanguage = .germanWithoutHyphens
            } else if window.traitOverrides.contains(UITraitTypesettingLanguage.self) {
                window.traitOverrides.remove(UITraitTypesettingLanguage.self)
            }
        }
    }
}

extension EnvironmentValues {
    /// Whether the app is one whose texts go without hyphens while no reader is on.
    @Entry var leavesOutHyphens = false
}

/// Where the setting applies, `automatic` replaces it. Elsewhere the text keeps
/// the language it has.
struct SystemTypesetting: ViewModifier {
    let isSystem: Bool
    @Environment(\.leavesOutHyphens) private var leavesOutHyphens

    func body(content: Content) -> some View {
        // Not with `isEnabled`, as in `unhyphenated`.
        if isSystem && leavesOutHyphens { content.typesettingLanguage(.automatic) } else { content }
    }
}

extension Locale.Language {
    /// "No linguistic content": the system adds no hyphen to such a text.
    static let withoutHyphens = Locale.Language(identifier: "zxx")

    /// Swiss German, for which iOS 18 and iOS 26 have no hyphens. They also know its
    /// closing mark “. With "zxx" they take it for an opening one: a line can begin
    /// with it, and the word after it breaks.
    static let germanWithoutHyphens = Locale.Language(identifier: "gsw")
}
