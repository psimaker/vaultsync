import Foundation
import SwiftUI
import Testing
@testable import VaultSync

/// The redesign's margins leave less of a line than the released look had
/// (decision 114). The narrowest iPhone screen is 375 pt wide; with Display
/// Zoom, or in a window on an iPad, a page can be 320 pt wide.
@Suite("The redesign fits on the narrowest screens")
struct RedesignNarrowScreenTests {
    static func column(of screen: CGFloat) -> CGFloat {
        screen - 2 * VaultLayoutValues.next.gutter
    }

    // MARK: The code of a Hub

    /// The words a Hub makes its codes from.
    static func codeWords() throws -> [String] {
        let list = ComponentGalleryTests.appDirectory
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("hub/pairing/code.go")
        let source = try String(contentsOf: list, encoding: .utf8)
        let start = try #require(source.range(of: "var wordList = [256]string{"))
        let end = try #require(source.range(of: "\n}", range: start.upperBound..<source.endIndex))
        return source[start.upperBound..<end.lowerBound].matches(of: /"([a-z]+)"/).map { $0.1.uppercased() }
    }

    @Test("No word of a Hub's code is longer than the fields allow for")
    func longestCodeWord() throws {
        let words = try Self.codeWords()
        #expect(words.count == 256)
        #expect(words.map(\.count).max() == HubCodeLine.longestWord)
    }

    @Test("Where the code stands in one line, each field holds its longest text and a point more", arguments: DynamicTypeSize.allCases)
    func codeLine(size: DynamicTypeSize) throws {
        let needed = try #require(Self.codeWords().map { HubCodeLine.wordWidth($0, at: size) }.max())
        for screen in stride(from: CGFloat(320), through: 440, by: 1) {
            let column = Self.column(of: screen)
            guard let line = HubCodeLine.line(in: .next, at: size, width: column) else { continue }
            let fields = column - line.numberWidth - 2 * HubCodeLine.dashWidth(at: size) - 4 * line.spacing
            #expect(needed + 1 <= fields / 2 - 2 * line.inset + 0.001, "\(screen) pt")
            #expect(HubCodeLine.wordWidth("42", at: size) + 1 <= line.numberWidth - 2 * line.inset, "\(screen) pt")
            #expect(line.numberWidth >= VaultMetrics.compactButtonHeight, "\(screen) pt")
        }
    }

    @Test("The code is one line at the default text size on an iPhone's own width, and its fields stand below each other where a line has no room")
    func codeArrangement() {
        #expect(HubCodeLine.line(in: .next, at: .large, width: Self.column(of: 375)) != nil)
        #expect(HubCodeLine.line(in: .next, at: .large, width: Self.column(of: 402))?.numberWidth == 84)
        #expect(HubCodeLine.line(in: .next, at: .large, width: Self.column(of: 320)) == nil)
        #expect(HubCodeLine.line(in: .next, at: .xxxLarge, width: Self.column(of: 375)) == nil)
        #expect(HubCodeLine.line(in: .next, at: .accessibility1, width: Self.column(of: 1024)) == nil)
    }

    @Test("The released line keeps its measures at every width", arguments: DynamicTypeSize.allCases)
    func releasedCodeLine(size: DynamicTypeSize) {
        for width: CGFloat? in [nil, 335, 362] {
            #expect(HubCodeLine.line(in: .classic, at: size, width: width)
                == (size.isAccessibilitySize ? nil : HubCodeLine(spacing: 8, inset: 8, numberWidth: 84)))
        }
    }

    // MARK: A command's option in a sentence

    /// At 375 pt a German line ended "den passenden --", the next one began "doctor".
    @Test("No line ends inside a command's option")
    @MainActor func commandOption() {
        func height(_ text: String, width: CGFloat) -> CGFloat {
            UIHostingController(rootView: Text(verbatim: text).font(.callout))
                .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
        }
        let text = "passenden --doctor Befehl"
        // Room for "passenden --" and for "doctor Befehl", not for "--doctor Befehl".
        let two = UIHostingController(rootView: Text(verbatim: "doctor Befehl").font(.callout))
            .sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)).width + 2
        #expect(height(text.keepingOptionsWhole(in: .next), width: two) > height(text, width: two))
        #expect(text.keepingOptionsWhole(in: .next).replacingOccurrences(of: "\u{2060}", with: "") == text)
        #expect(text.keepingOptionsWhole(in: .classic) == text)
    }

    // MARK: Names, paths and addresses

    @MainActor static func picture(_ content: some View, width: CGFloat, language: String) throws -> Data {
        let view = content
            .typesettingLanguage(Locale.Language(identifier: language))
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width, alignment: .leading)
        return try #require(ImageRenderer(content: view).uiImage?.pngData())
    }

    /// At 375 pt and the largest text size the system broke "2026-10-0/5.md",
    /// "Roadma-/p.md" and "192.168./1.20:839/0".
    @Test("The lines of a name, a path or an address end at its own signs", arguments: [
        ("2026-10-", "05.md"), ("Roadmap", ".md"), ("Daily/", "2026"), ("192.168.1.", "20:8390"), ("nas.local", ":8390"),
    ], ["en", "de"])
    @MainActor func exactText(lines: (String, String), language: String) throws {
        // With the same marks in it: without them the system sets ".1" a little closer.
        let two = Text(verbatim: ExactText.breakingAtSigns("\(lines.0)\n\(lines.1)"))
        let room = UIHostingController(rootView: two)
            .sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)).width
        #expect(try Self.picture(ExactText(lines.0 + lines.1, in: .next), width: room + 1, language: language)
            == Self.picture(two, width: room + 1, language: language))
    }

    @Test("A name shown letter by letter can break at its own signs and keeps every letter", arguments: [
        ("Projects/Q3 notes/2026-10-05.v2.md", ["Projects/", "Q3 notes/", "2026-", "10-", "05", ".v2", ".md"]),
        ("192.168.1.20:8390", ["192.", "168.", "1.", "20", ":8390"]),
    ])
    func exactLetters(name: String, parts: [String]) {
        let shown = ExactText.breakingAtSigns(name)
        #expect(shown.split(separator: "\u{200B}").map(String.init) == parts)
        #expect(shown.replacingOccurrences(of: "\u{200B}", with: "") == name)
    }

    @Test("The pages that show names and the text of notes ask for it", arguments: [
        ("Views/ConflictListView.swift", "exactTitle: true"),
        ("Views/SyncActivityView.swift", "isExact: Self.showsPath(event)"),
        ("Views/LineDiffView.swift", ".unhyphenated(ExactText.keepsLetters(of: line.text))"),
        ("Views/ConflictDiffView.swift", "let text = Self.version(content)"),
    ])
    func exactPages(path: String, call: String) throws {
        #expect(try ComponentGalleryTests.source(path).contains(call))
    }

    @Test("Words that are no name keep the system's hyphens")
    @MainActor func ordinaryText() throws {
        let word = "Synchronisierungseinstellungen"
        #expect(try Self.picture(ExactText(word, isExact: false, in: .next), width: 120, language: "de")
            == Self.picture(Text(word), width: 120, language: "de"))
        #expect(try Self.picture(ExactText(word, in: .next), width: 120, language: "de")
            != Self.picture(Text(word), width: 120, language: "de"))
    }

    @Test("The released look draws every text as it was, whatever a call asks for", arguments: [
        "Synchronisierungseinstellungen.md", "192.168.1.20:8390",
    ])
    @MainActor func releasedText(text: String) throws {
        #expect(!ExactText.keepsLetters(of: text, in: .classic))
        for width in stride(from: CGFloat(60), through: 200, by: 20) {
            #expect(try Self.picture(ExactText(text, in: .classic), width: width, language: "de")
                == Self.picture(Text(text), width: width, language: "de"), "\(width) pt")
        }
    }

    @Test("Chinese, Japanese and Korean text stays with the system, whatever the app's language", arguments: [
        ("Daily/2026-10-05.md", true), ("Überschriften/„Äpfel“ – Müsli.md", true), ("Планы/🗓 Ñandú.md", true),
        ("每日笔记/2026-10-05.md", false), ("Notes 議事録.md", false), ("ひらがな", false), ("カタカナ", false), ("ｶﾀｶﾅ", false),
        ("회의.md", false), ("회의.md".decomposedStringWithCanonicalMapping, false), ("𠮷.md", false),
    ])
    func scripts(text: String, keepsLetters: Bool) {
        #expect(ExactText.keepsLetters(of: text, in: .next) == keepsLetters)
        #expect(ExactText(text, in: .next).isExact == keepsLetters)
    }

    /// Without the text's own language the system ends such a line inside a word.
    @Test("The lines of a Japanese or Chinese name end where the system ends them", arguments: [
        ("今日の会議の記録と画面の設定について.md", "ja"), ("为什么同一笔记会有两个版本以及怎么办.md", "zh-Hans"),
    ])
    @MainActor func wordsWithoutSpaces(name: String, language: String) throws {
        var others = 0
        for width in stride(from: CGFloat(80), through: 260, by: 20) {
            let released = try Self.picture(Text(name), width: width, language: language)
            #expect(try Self.picture(ExactText(name, in: .next), width: width, language: language) == released, "\(width) pt")
            others += try Self.picture(Text(name).unhyphenated(), width: width, language: language) == released ? 0 : 1
        }
        #expect(others > 0)
    }

    /// What `SyncthingManager` writes: the path alone, or a sentence that names it.
    @Test("An activity shows its detail letter by letter only where it is the path", arguments: [
        ("Projects/a.md", "Projects/a.md", true), ("Projects/a.md: permission denied.", "Projects/a.md", false),
        ("Folder reported an error.", nil, false), ("192.168.1.20:22000", nil, false),
    ] as [(String, String?, Bool)])
    func activityDetail(detail: String, path: String?, isPath: Bool) {
        let event = SyncEventItem(
            id: 1, kind: .fileError, date: .distantPast, title: "", detail: detail, folderID: nil, deviceID: nil, filePath: path
        )
        #expect(SyncActivityView.showsPath(event) == isPath)
    }

    @Test("The heading of a conflict adds no hyphen to the note's name or its folder", arguments: ["en", "de"])
    @MainActor func conflictHeading(language: String) throws {
        let heading = ConflictHeading(fileName: "Reisevorbereitungen.md", folder: "Projekte/Familienunterlagen", date: "", attribution: "")
        for width in stride(from: CGFloat(80), through: 200, by: 20) {
            #expect(try Self.picture(heading, width: width, language: language)
                == Self.picture(heading, width: width, language: "zxx"), "\(width) pt")
        }
    }

    @Test("A version of a note gets no hyphen that is not in the note")
    @MainActor func noteVersion() throws {
        let version = ConflictDiffView.version("- Reisevorbereitungen und Familienunterlagen", in: .next)
        for width in stride(from: CGFloat(80), through: 200, by: 20) {
            #expect(try Self.picture(version, width: width, language: "de")
                == Self.picture(version, width: width, language: "zxx"), "\(width) pt")
        }
    }

    // MARK: The hairlines of a list

    /// Turned to landscape, a page's rows keep their margin and only get wider.
    @Test("The hairlines of a list reach the margin after the device is turned")
    @MainActor func hairlines() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 375, height: 700)
        let page = UIHostingController(rootView: NavigationStack {
            VaultFlatList { ForEach(0..<3, id: \.self) { Text(verbatim: "Row \($0)") } }
        })
        window.rootViewController = page
        window.isHidden = false
        defer { window.isHidden = true }
        try await Self.waitForHairlines(in: window, from: 24, to: 351)
        page.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 50, bottom: 0, right: 50)
        window.frame.size.width = 812
        window.layoutIfNeeded()
        try await Self.waitForHairlines(in: window, from: 74, to: 738)
    }

    @MainActor static func waitForHairlines(in window: UIWindow, from left: CGFloat, to right: CGFloat) async throws {
        func lines(_ view: UIView) -> [CGRect] {
            let isLine = String(describing: type(of: view)).contains("SeparatorView") && !view.isHidden
            return (isLine ? [view.convert(view.bounds, to: window)] : []) + view.subviews.flatMap(lines)
        }
        var found: [CGRect] = []
        for _ in 0..<50 {
            found = lines(window)
            if !found.isEmpty, found.allSatisfy({ abs($0.minX - left) < 1 && abs($0.maxX - right) < 1 }) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record(found.isEmpty
            ? "no view of a hairline was found: the search by the system's class name no longer works, the layout was not looked at"
            : "the hairlines are at \(found.map { "\($0.minX) to \($0.maxX)" }), not \(left) to \(right)")
    }

    // MARK: A page's large title

    @Test("A large title that no margin saves from being cut stands in the bar", arguments: [
        (width: CGFloat(375), title: CGFloat(343), isInBar: false), (375, 344, true), (402, 344, false), (320, 289, true),
    ])
    func longTitle(width: CGFloat, title: CGFloat, isInBar: Bool) {
        #expect(NavigationBarMargin.putsTitleInBar(width: width, titleWidth: title) == isInBar)
    }

    /// A page whose title always stands in the bar gets no large one by a turn.
    @Test("At the largest text size a large title moves with the page's width, and the page's own mode comes back", arguments: [
        UINavigationItem.LargeTitleDisplayMode.always, .automatic, .never,
    ])
    @MainActor func longTitleMoves(mode: UINavigationItem.LargeTitleDisplayMode) async throws {
        let page = UIViewController()
        page.navigationItem.title = "Einstellungen"
        page.navigationItem.largeTitleDisplayMode = mode
        let controller = NavigationBarMargin.Controller()
        controller.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        page.addChild(controller)
        let navigation = UINavigationController(rootViewController: page)
        controller.updateTraitsIfNeeded()
        controller.view.frame.size.width = 375
        controller.viewIsAppearing(false)
        controller.viewWillLayoutSubviews()
        #expect(page.navigationItem.largeTitleDisplayMode == .never)
        // An update of the page asks for its own mode again, with no layout after it.
        page.navigationItem.largeTitleDisplayMode = mode
        #expect(page.navigationItem.largeTitleDisplayMode == .never)
        controller.view.frame.size.width = 834
        controller.viewWillLayoutSubviews()
        #expect(page.navigationItem.largeTitleDisplayMode == mode)

        // The page gets a title that fits, then one that does not.
        controller.view.frame.size.width = 375
        controller.viewWillLayoutSubviews()
        for (title, shown) in [("NAS", mode), ("Familiencomputer", .never)] {
            page.navigationItem.title = title
            for _ in 0..<50 where page.navigationItem.largeTitleDisplayMode != shown {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(page.navigationItem.largeTitleDisplayMode == shown, "\(title)")
        }
        _ = navigation
    }

    // MARK: The setup's button

    /// At the largest text size the note took 165 of the 667 pt of an iPhone SE.
    @Test("The note under the setup's button scrolls with the page only in the redesign at the accessibility sizes", arguments: DynamicTypeSize.allCases)
    func setupNote(size: DynamicTypeSize) {
        #expect(!OnboardingView.noteScrolls(in: .classic, isAccessibilitySize: size.isAccessibilitySize))
        #expect(OnboardingView.noteScrolls(in: .next, isAccessibilitySize: size.isAccessibilitySize) == (size >= .accessibility1))
    }

    @Test("The setup shows the note in one of the two places, whichever it is")
    func setupNoteIsShown() throws {
        let source = try ComponentGalleryTests.source("Views/OnboardingView.swift")
        #expect(source.contains("if noteScrolls { cloudNote }"))
        #expect(source.contains("if !noteScrolls {\n                cloudNote"))
    }

    // MARK: The Device ID

    /// At 375 pt a line ended inside ZC6LQW3, and German put a hyphen there.
    @Test("A Device ID has no hyphen but its own, whatever the language", arguments: ["en", "de", "es", "zh-Hans"])
    @MainActor func deviceID(language: String) throws {
        let id = MonoField.whole("T2MXH7R-WQ4ZLK9-D3NPC6V-8YBGJ5S-K7FRX2Q-HM9VTD4-ZC6LQW3-P5NJB8R")
        for width in stride(from: CGFloat(250), through: 330, by: 10) {
            #expect(try Self.picture(id, width: width, language: language)
                == Self.picture(id, width: width, language: "zxx"), "\(width) pt")
        }
    }
}
