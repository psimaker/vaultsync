import SwiftUI
import Testing
import UIKit
@testable import VaultSync

/// The language that keeps the system's hyphens out of a text, "zxx", reaches a
/// screen reader too, as the language to speak. It stands for no language at all.
@Suite("No screen reader is given the language that keeps hyphens out of a text", .serialized)
@MainActor
struct SpokenTextTests {
    /// What a screen reader is given for one element.
    struct Spoken: Equatable {
        var label: String
        var value = ""
        var languages: [String] = []
    }

    static let path = "Projekte/Veröffentlichungsplan 2026-10-05.md"
    static let note = "# Montag\n\n- Reisevorbereitungen für „Äpfel“"
    static let copy = "# Montag\n\n- Familienunterlagen für 192.168.1.20"
    static let command = RelayServerSetupView.previewCommand

    /// The elements, and a scroller that has a name, before what it holds.
    static func elements(in object: NSObject) -> [NSObject] {
        if object.isAccessibilityElement { return [object] }
        let own = (object as? UIScrollView)?.accessibilityLabel == nil ? [] : [object]
        if let children = object.accessibilityElements {
            return own + children.compactMap { $0 as? NSObject }.flatMap(elements)
        }
        if let view = object as? UIView { return own + view.subviews.flatMap(elements) }
        return own + (0..<max(0, object.accessibilityElementCount()))
            .compactMap { object.accessibilityElement(at: $0) as? NSObject }
            .flatMap(elements)
    }

    static func languages(of text: NSAttributedString?) -> [String] {
        guard let text else { return [] }
        var found: [String] = []
        text.enumerateAttribute(.accessibilitySpeechLanguage, in: NSRange(location: 0, length: text.length)) { language, _, _ in
            if let language { found.append("\(language)") }
        }
        return found
    }

    /// The system makes the elements only while something reads the screen. This is
    /// the switch its UI tests use, which has no public name.
    static func turnReading(on isOn: Bool) throws -> Bool {
        let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW)
        let state = try #require(dlsym(library, "_AXSAutomationEnabled"), "the switch is gone: no element was read")
        let change = try #require(dlsym(library, "_AXSSetAutomationEnabled"), "the switch is gone: no element was read")
        let before = unsafeBitCast(state, to: (@convention(c) () -> Int32).self)() & 0xFF != 0
        unsafeBitCast(change, to: (@convention(c) (Int32) -> Void).self)(isOn ? 1 : 0)
        return before
    }

    static func spoken(_ page: some View, count: Int = 1) async throws -> [Spoken] {
        let before = try turnReading(on: true)
        defer { _ = try? turnReading(on: before) }
        let window = try Issue677GermanTextTests.window(page)
        defer { window.isHidden = true }
        let root = try #require(window.rootViewController?.view)
        _ = await Issue677GermanTextTests.becomes { elements(in: root).count == count }
        return elements(in: root).map { element in
            Spoken(
                label: element.accessibilityLabel ?? "", value: element.accessibilityValue ?? "",
                languages: languages(of: element.accessibilityAttributedLabel) + languages(of: element.accessibilityAttributedValue))
        }
    }

    @Test("Without a label of its own such a text hands the language over")
    func plainText() async throws {
        #expect(try await Self.spoken(Text(Self.path).unhyphenated()) == [Spoken(label: Self.path, languages: ["zxx"])])
    }

    @Test("A name is read letter for letter")
    func name() async throws {
        #expect(try await Self.spoken(ExactText(Self.path, in: .next)) == [Spoken(label: Self.path)])
    }

    /// Who cannot see the page decides by these words which note to keep.
    @Test("Each version of a note is read with its own words")
    func versions() async throws {
        let page = VStack {
            ConflictDiffView.version(Self.note, in: .next)
            ConflictDiffView.version(Self.copy, in: .next)
        }
        #expect(try await Self.spoken(page, count: 2) == [Spoken(label: Self.note), Spoken(label: Self.copy)])
        let source = try ComponentGalleryTests.source("Views/ConflictDiffView.swift")
        #expect(source.contains("fileSection(.note, content: note)\n                fileSection(.copy, content: copy)"))
        #expect(source.components(separatedBy: "fileSection(.").count == 4)
        #expect(source.components(separatedBy: "fileSection(.copy, content: copy)").count == 3)
    }

    @Test("A command is the value of its element")
    func commandValue() async throws {
        let box = RelayServerSetupView.commandBox(Self.command, accessibilityLabelKey: "Preview command", in: .next)
        #expect(try await Self.spoken(box) == [Spoken(label: "Preview command", value: Self.command)])
    }

    /// The language here stands for the one the app's window can have (#677).
    @Test("The released look and the words for an empty note hand over what a plain text does")
    func released() async throws {
        let page = VStack {
            ExactText(Self.path, in: .classic)
            ConflictDiffView.version(Self.note, in: .classic)
            ConflictDiffView.version("", in: .next)
            RelayServerSetupView.commandBox(Self.command, accessibilityLabelKey: "Preview command", in: .classic)
        }
        let plain = VStack {
            Text(Self.path)
            Text(Self.note)
            Text(L10n.tr("(empty or unreadable)"))
            ScrollView(.horizontal) { Text(Self.command).textSelection(.enabled) }
                .accessibilityLabel("Preview command" as String)
                .accessibilityValue(Self.command)
        }
        let found = try await Self.spoken(page.typesettingLanguage(.germanWithoutHyphens), count: 5)
        #expect(found.prefix(3).map(\.languages.count) == [1, 1, 1])
        #expect(found.dropFirst(3).map(\.label) == ["Preview command", Self.command])
        #expect(try await found == Self.spoken(plain.typesettingLanguage(.germanWithoutHyphens), count: 5))
        // A scroller hands over no language, so the choice shows in the source only.
        let source = try ComponentGalleryTests.source("Views/RelayServerSetupView.swift")
        #expect(source.contains(".accessibilityLabel(revision == .next ? Text(spoken: label) : Text(label))"))
        #expect(source.contains(".accessibilityValue(revision == .next ? Text(spoken: command) : Text(command))"))
    }
}
