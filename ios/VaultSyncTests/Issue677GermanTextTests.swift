import SwiftUI
import Testing
import UIKit
@testable import VaultSync

/// On iOS 18 and iOS 26 the first setup said "verbinde zuerst deinen Obsidian-Or…":
/// the system measured a German text with its hyphens and drew it with other lines.
@Suite("German texts keep their last words before iOS 27 (#677)")
@MainActor
struct Issue677GermanTextTests {
    nonisolated static let german = Locale.Language(identifier: "de")
    nonisolated static let languages = Bundle.main.localizations.filter { $0 != "Base" }.sorted()

    // MARK: The rule

    @Test("Only German, before iOS 27 and with no reader on, goes without hyphens")
    func rule() {
        #expect(Set(Self.languages).isSuperset(of: ["de", "en", "es", "zh-Hans"]))
        var applies: [String] = []
        for language in Self.languages {
            for beforeIOS27 in [false, true] {
                for isReaderOn in [false, true] where GermanTypesetting.leavesOutHyphens(
                    in: Locale.Language(identifier: language), beforeIOS27: beforeIOS27, isReaderOn: isReaderOn
                ) {
                    applies.append("\(language), before iOS 27: \(beforeIOS27), reader: \(isReaderOn)")
                }
            }
        }
        #expect(applies == ["de, before iOS 27: true, reader: false"])
    }

    @Test("One reader is enough")
    func readers() {
        for voiceOver in [false, true] {
            for switchControl in [false, true] {
                for speakScreen in [false, true] {
                    let readers = ScreenReaders(
                        voiceOver: voiceOver, switchControl: switchControl, speakScreen: speakScreen)
                    #expect(readers.isOn == [voiceOver, switchControl, speakScreen].contains(true), "\(readers)")
                }
            }
        }
    }

    @Test("The app asks for it at its root and knows the system it runs on")
    func root() throws {
        #expect(try ComponentGalleryTests.source("App/VaultSyncApp.swift").contains(".keepingGermanTextWhole()"))
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #expect(GermanTypesetting.isBeforeIOS27 == (major < 27))
    }

    // MARK: The window

    @Observable final class Shown {
        var readers = ScreenReaders()
        var sheet = false
        var found: [String: Bool] = [:]
    }

    /// Notes whether the texts at its place are said to go without hyphens.
    struct Noting: View {
        let name: String
        let shown: Shown
        @Environment(\.leavesOutHyphens) private var leavesOutHyphens

        var body: some View {
            Text(verbatim: name).onAppear { shown.found[name] = leavesOutHyphens }
        }
    }

    struct Page: View {
        @Bindable var shown: Shown

        var body: some View {
            Text(verbatim: "Page")
                .background { WindowTypesetting(language: german, beforeIOS27: true, readers: shown.readers) }
                .sheet(isPresented: $shown.sheet) { Noting(name: "Sheet", shown: shown) }
        }
    }

    static func window(_ root: some View) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: root)
        window.isHidden = false
        return window
    }

    /// Waits for SwiftUI's next update.
    static func becomes(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    @Test("The setting reaches a page and its sheet")
    func sheet() async throws {
        let shown = Shown()
        let window = try Self.window(Page(shown: shown).keepingGermanTextWhole(in: Self.german, beforeIOS27: true))
        defer { window.isHidden = true }
        let page = try #require(window.rootViewController)
        #expect(await Self.becomes { page.traitCollection.typesettingLanguage == .germanWithoutHyphens })
        shown.sheet = true
        #expect(await Self.becomes { page.presentedViewController?.traitCollection.typesettingLanguage == .germanWithoutHyphens })
        #expect(await Self.becomes { shown.found["Sheet"] == true })
        page.dismiss(animated: false)
    }

    @Test("A reader takes the setting off the window, and it returns when the reader goes off", arguments: [
        ScreenReaders(voiceOver: true), ScreenReaders(switchControl: true), ScreenReaders(speakScreen: true),
    ])
    func readerSwitch(reader: ScreenReaders) async throws {
        let shown = Shown()
        let window = try Self.window(Page(shown: shown))
        defer { window.isHidden = true }
        #expect(await Self.becomes { window.traitCollection.typesettingLanguage == .germanWithoutHyphens })
        shown.readers = reader
        #expect(await Self.becomes { !window.traitOverrides.contains(UITraitTypesettingLanguage.self) })
        #expect(window.traitCollection.typesettingLanguage != .germanWithoutHyphens)
        shown.readers = ScreenReaders()
        #expect(await Self.becomes { window.traitCollection.typesettingLanguage == .germanWithoutHyphens })
    }

    @Test("Each window has the setting from its own root")
    func windows() async throws {
        let shown = Shown()
        func window(_ name: String, _ language: Locale.Language, beforeIOS27: Bool) throws -> UIWindow {
            try Self.window(Noting(name: name, shown: shown)
                .keepingGermanTextWhole(in: language, beforeIOS27: beforeIOS27))
        }
        let before = try window("iOS 26", Self.german, beforeIOS27: true)
        let others = try [
            window("iOS 27", Self.german, beforeIOS27: false),
            window("English", Locale.Language(identifier: "en"), beforeIOS27: true),
        ]
        defer { ([before] + others).forEach { $0.isHidden = true } }
        #expect(await Self.becomes { before.traitCollection.typesettingLanguage == .germanWithoutHyphens })
        for other in others {
            #expect(!other.traitOverrides.contains(UITraitTypesettingLanguage.self))
        }
        #expect(await Self.becomes { shown.found == ["iOS 26": true, "iOS 27": false, "English": false] })
    }

    // MARK: The texts that lost words

    struct Place: CustomTestStringConvertible {
        let name: String
        /// An English key of `Localizable.strings`, or the start of a long one.
        let key: String
        var arguments: [any CVarArg & Sendable] = []
        let font: Font
        var alignment = TextAlignment.leading
        var size = DynamicTypeSize.accessibility5
        /// A width at which the last words were missing.
        let width: CGFloat
        var testDescription: String { name }

        func german() throws -> String {
            let table = try TestSupport.localizedStrings("de")
            let found = table[key].map { [$0] } ?? table.filter { $0.key.hasPrefix(key) }.map(\.value)
            #expect(found.count == 1)
            return String(format: try #require(found.first), arguments: arguments)
        }
    }

    nonisolated static let places = [
        Place(name: "The offer in the first setup", key: "Offer “%@” received — connect your Obsidian folder first.",
              arguments: ["Recipes"], font: .subheadline, size: .large, width: 264),
        Place(name: "The folder prompt", key: "Connect Obsidian to accept shares", font: .body.weight(.semibold), width: 218),
        Place(name: "The way to the maintenance page", key: "Rotation, Revocation & Recovery", font: .body, width: 288),
        Place(name: "The note on a lost key", key: "If this app key is lost", font: .caption, width: 318),
        Place(name: "The Hubs found", key: "Found %d Hubs on this network. Choose yours.",
              arguments: [2], font: .body.weight(.semibold), width: 324),
        Place(name: "The capability check", key: "Check Authenticated Capability",
              font: .body.weight(.medium), alignment: .center, width: 316),
        Place(name: "The upload's wait", key: "Upload pending after %d of 8 exact polls",
              arguments: [3], font: .body.weight(.semibold), width: 336),
        Place(name: "The maintenance heading", key: "Revocation and recovery", font: .title3.weight(.semibold), width: 314),
        Place(name: "The server setup's end", key: "That’s the whole setup", font: .callout, width: 326),
        Place(name: "The support text", key: "VaultSync is an independent", font: .callout, width: 356),
    ]

    /// The gray values of a text as the screen draws it, at two pixels per point.
    static func picture(_ text: Text, _ place: Place, width: CGFloat, in language: Locale.Language) throws -> [UInt8] {
        let renderer = ImageRenderer(content: text
            .font(place.font)
            .multilineTextAlignment(place.alignment)
            .fixedSize(horizontal: false, vertical: true)
            .typesettingLanguage(language)
            .frame(width: width, alignment: .leading)
            .environment(\.dynamicTypeSize, place.size)
            .environment(\.displayScale, 2)
            .background(.white))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        var pixels = [UInt8](repeating: 0, count: image.width * image.height)
        let context = try #require(CGContext(
            data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return pixels + [UInt8(image.height & 255)]
    }

    /// A text is cut when another last letter makes no difference. Several are tried:
    /// a letter can move the word's hyphens and with them the lines.
    static func isWhole(_ text: String, _ place: Place, width: CGFloat, in language: Locale.Language) throws -> Bool {
        let drawn = try picture(Text(verbatim: text), place, width: width, in: language)
        let lastLetter = text.lastIndex(where: \.isLetter)
        let end = try #require(lastLetter)
        for letter in ["m", "r", "s", "t", "l", "u"] where letter != String(text[end]) {
            let other = text.replacingCharacters(in: end...end, with: letter)
            if try picture(Text(verbatim: other), place, width: width, in: language) == drawn { return false }
        }
        return true
    }

    @Test("A text that lost words is whole at every width", arguments: places)
    func whole(place: Place) throws {
        let text = try place.german()
        for width in [place.width] + Array(stride(from: CGFloat(200), through: 370, by: 10)) {
            #expect(try Self.isWhole(text, place, width: width, in: .germanWithoutHyphens), "\(width) pt")
        }
        // With the system's hyphens it loses them, up to iOS 26.
        #expect(try Self.isWhole(text, place, width: place.width, in: Self.german) == !GermanTypesetting.isBeforeIOS27)
    }

    // MARK: The closing mark

    /// The lines of a text at the largest size.
    static func lines(_ text: String, width: CGFloat, in language: Locale.Language) throws -> [String] {
        final class Drawn: @unchecked Sendable { var starts: [Int] = [] }
        struct Noting: TextRenderer {
            let drawn: Drawn
            func draw(layout: Text.Layout, in context: inout GraphicsContext) {
                let firsts = layout.compactMap { $0.first?.characterIndices.first }
                drawn.starts = firsts.map { firsts[0].distance(to: $0) }
            }
        }
        let drawn = Drawn()
        let renderer = ImageRenderer(content: Text(verbatim: text)
            .font(.body)
            .textRenderer(Noting(drawn: drawn))
            .typesettingLanguage(language)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width, alignment: .leading)
            .environment(\.dynamicTypeSize, .accessibility5))
        _ = try #require(renderer.cgImage)
        let units = Array(text.utf16)
        return zip(drawn.starts, drawn.starts.dropFirst() + [units.count]).map {
            String(decoding: units[$0..<$1], as: UTF16.self).trimmingCharacters(in: .whitespaces)
        }
    }

    /// With "zxx" the setup said "Angebot „Recipes“ e", "rhalten".
    @Test("The word after a closing mark stays whole where it fits", arguments: [
        ("Offer “%@” received — accepting…", "erhalten"), ("Offer “%@” needs your attention.", "braucht"),
    ])
    func closingMark(key: String, word: String) throws {
        let text = try Place(name: key, key: key, arguments: ["Recipes"], font: .body, width: 0).german()
        for width in stride(from: CGFloat(240), through: 370, by: 10) {
            let lines = try Self.lines(text, width: width, in: .germanWithoutHyphens)
            for whole in ["„Recipes“", word] {
                #expect(lines.count > 2 && lines.contains { $0.contains(whole) }, "\(width) pt: \(lines)")
            }
        }
    }

    // MARK: Texts with a language of their own

    @Test("A translation's own language wins over the setting")
    func ownLanguage() throws {
        let place = Place(name: "Privacy Policy", key: "Privacy Policy", font: .body, width: 324)
        let german = try place.german()
        var tagged = AttributedString(german)
        tagged.languageIdentifier = "de"
        let plain = try Self.picture(Text(verbatim: german), place, width: place.width, in: .germanWithoutHyphens)
        #expect(try Self.picture(Text(tagged), place, width: place.width, in: .germanWithoutHyphens) != plain)
    }

    /// `Text("…")` takes such a language from its translation, `L10n.tr` does not.
    /// The words of bars and alerts are UIKit's, which adds no hyphens. Relay Diagnostics
    /// still holds string keys.
    @Test("No text that can wrap is made from a string key")
    func stringKeys() throws {
        let views = ComponentGalleryTests.appDirectory.appendingPathComponent("Views")
        let barsAndAlerts: Set = [
            "OK", "Cancel", "Done", "Add", "Remove", "–",
            "The device will be disconnected and removed from all shared folders.",
        ]
        // On iOS 18 a section's title made from a key is read in the capitals it is drawn in.
        let readAsDrawn: Set = [#"Section("Device ID")"#, #"Section("Name (optional)")"#]
        var found: [String] = []
        for file in try FileManager.default.contentsOfDirectory(atPath: views.path).sorted()
        where file.hasSuffix(".swift") && file != "RelayDiagnosticsView.swift" {
            let source = try String(contentsOf: views.appendingPathComponent(file), encoding: .utf8)
            for match in source.matches(of: /\b(Text|Label|Button|Section|Toggle|ProgressView|LabeledContent|ContentUnavailableView)\(\s*"([^"]*)"/)
            where !barsAndAlerts.contains(String(match.2)) {
                let element = "\(match.1)(\"\(match.2)\")"
                if !readAsDrawn.contains(element) { found.append("\(file): \(element)") }
            }
            // A field's prompt stays on one line.
            for line in source.split(separator: "\n")
            where line.contains("LocalizedStringKey") && !line.contains("func prompt(") {
                found.append("\(file): \(line)")
            }
        }
        #expect(found.isEmpty, "\(found)")
    }

    // MARK: Texts that keep the system's typesetting

    /// On iOS 18.0 a conflict of two versions with 1,500 lines each took 18 s to open
    /// instead of 6, in every language, for two modifiers that were switched off.
    @Test("No view asks for a language and switches it off")
    func unusedLanguage() throws {
        let app = ComponentGalleryTests.appDirectory
        var calls = 0
        for directory in [app, app.deletingLastPathComponent().appendingPathComponent("VaultSyncWidget")] {
            let files = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                let source = try String(contentsOf: file, encoding: .utf8)
                for call in source.matches(of: /typesettingLanguage\((?:[^()]|\([^()]*\))*\)/) {
                    calls += 1
                    #expect(!call.output.contains("isEnabled"), "\(file.lastPathComponent): \(call.output)")
                }
            }
        }
        #expect(calls >= 2)
    }

    @Test("The two modifiers change a text only where they apply", arguments: [false, true])
    func choices(applies: Bool) throws {
        func picture(_ view: some View, _ language: String) throws -> Data {
            try RedesignNarrowScreenTests.picture(view, width: 120, language: language)
        }
        let plain = Text(verbatim: "Synchronisierungseinstellungen")
        #expect(try (picture(plain.unhyphenated(applies), "de") == picture(plain, "de")) == !applies)
        for leavesOutHyphens in [false, true] {
            let text = plain.systemTypesetting(applies).environment(\.leavesOutHyphens, leavesOutHyphens)
            #expect(try (picture(text, "zxx") == picture(plain, "zxx")) == !(applies && leavesOutHyphens))
        }
    }

    // MARK: Chinese, Japanese and Korean

    /// #673 leaves them to the system, which keeps the words of a line whole.
    @Test("In the redesign a name in Chinese, Japanese or Korean stays with the system")
    func otherScripts() throws {
        let text = "Angebot „가족 회의 기록과 프로젝트 자료 노트“ erhalten — verbinde zuerst deinen Obsidian-Ordner."
        func picture(_ view: some View, _ language: String) throws -> Data {
            try RedesignNarrowScreenTests.picture(view, width: 291, language: language)
        }
        let plain = Text(verbatim: text)
        let name = ExactText(text, in: .next).environment(\.leavesOutHyphens, true)
        #expect(try picture(plain, "de") != picture(plain, "gsw"))
        #expect(try picture(name, "de") == picture(name, "gsw"))
        // Where the setting does not apply, such a text keeps the language it has.
        #expect(try picture(plain.systemTypesetting(), "de") == picture(plain, "de"))
        #expect(!ExactText.staysWithSystem(text, in: .classic))
        #expect(!ExactText.staysWithSystem("Angebot", in: .next))
    }

    @Test("So do the lines of a note", arguments: [
        ("Views/LineDiffView.swift", ".systemTypesetting(ExactText.staysWithSystem(line.text))"),
        ("Views/ConflictDiffView.swift", ".systemTypesetting(!content.isEmpty && ExactText.staysWithSystem(content, in: revision))"),
    ])
    func notes(path: String, call: String) throws {
        #expect(try ComponentGalleryTests.source(path).contains(call))
    }
}
