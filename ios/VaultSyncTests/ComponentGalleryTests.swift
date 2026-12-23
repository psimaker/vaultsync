import Foundation
import Testing
@testable import VaultSync

/// The gallery is where a change to a shared component is looked at, so a
/// component missing from it would change unseen.
@Suite("The component gallery shows every shared component")
struct ComponentGalleryTests {
    /// Used by other components only; the gallery shows them there.
    static let internalModifiers: Set<String> = ["vaultLeadingSlot", "vaultListBackground", "vaultListRows"]

    /// `ios/VaultSync/`, from this file's place in `ios/VaultSyncTests/`.
    static var appDirectory: URL {
        URL(fileURLWithPath: "\(#filePath)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("VaultSync")
    }

    static func source(_ path: String) throws -> String {
        try String(contentsOf: appDirectory.appendingPathComponent(path), encoding: .utf8)
    }

    @Test("The preview fixture opens it")
    func isAPreviewScreen() {
        #expect(DesignPreviewFixture.Screen(rawValue: "components") == .components)
    }

    @Test("Every component of the design system and the external link is in it")
    func showsEveryComponent() throws {
        let designSystem = try Self.source("Views/DesignSystem.swift") + Self.source("Views/StatusMarks.swift")
        let views = designSystem.matches(of: /(?m)^struct (\w+)(?:<.+>)?: (?:View|Layout) \{/).map { String($0.1) }
        let styles = designSystem.matches(of: /(?m)^    static (?:func|var) (vault\w*)/).map { String($0.1) }
        let modifiers = designSystem.matches(of: /(?m)^    func (vault\w+)/).map { String($0.1) }
            .filter { !Self.internalModifiers.contains($0) }
        #expect(views.contains("VaultRow") && views.contains("StatusLine") && styles.contains("vaultLink") && modifiers == ["vaultCard"])

        let gallery = try ["", "Controls", "Rows", "Status", "Marks"]
            .map { try Self.source("App/ComponentGallery\($0).swift") }
            .joined()
            .split(separator: "\n")
            .filter { !$0.drop(while: \.isWhitespace).hasPrefix("//") }
            .joined(separator: "\n")
        for view in views + ["ExternalLinkButton"] {
            #expect(gallery.contains(try Regex("\\b\(view)( \\{|\\()")), "\(view) is not in the gallery")
        }
        for name in styles + modifiers {
            #expect(gallery.contains(try Regex("\\.\(name)\\b")), "\(name) is not in the gallery")
        }
    }
}
