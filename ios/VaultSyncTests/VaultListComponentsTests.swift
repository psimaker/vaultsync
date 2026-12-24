import SwiftUI
import Testing
@testable import VaultSync

/// What the rows of the system lists, the settings and the server setup choose
/// in each design revision (decision 114).
@Suite("Each design revision has its own form for the rows of a system list")
struct VaultListComponentsTests {
    @Test("Rows keep the page margin, and the readable width where there is more room", arguments: [
        (width: 320, margin: 24), (width: 402, margin: 24), (width: 728, margin: 24), (width: 880, margin: 100),
    ])
    func margin(width: CGFloat, margin: CGFloat) {
        #expect(VaultFlatList<EmptyView>.margin(in: width) == margin)
    }

    @Test("A heading of one word stays on its line; longer ones and Chinese wrap")
    func headingLines() {
        #expect(VaultListHeader.lineLimit(for: "Recommended") == 1)
        #expect(VaultListHeader.lineLimit(for: "Found in this vault") == nil)
        #expect(VaultListHeader.lineLimit(for: "建议跳过") == nil)
    }

    @Test("What asks for something has a mark of its own")
    func marks() {
        #expect(VaultListStatus.mark(of: .success) == .check)
        #expect(VaultListStatus.mark(of: .attention) == .triangle)
        #expect(VaultListStatus.mark(of: .error) == .octagon)
        for tone in [VaultTone.neutral, .accent, .starting, .info, .inactive] {
            #expect(VaultListStatus.mark(of: tone) == .hourglass)
        }
    }

    @Test("A released glyph of the settings keeps its tint; a redesigned one takes the row's")
    func settingsGlyph() {
        for released in [Color.vaultAccent, .vaultSecondaryLabel] {
            #expect(SettingsView.tint(released, in: .classic) == released)
            #expect(SettingsView.tint(released, in: .next) == nil)
        }
    }

    @Test("The server setup fills copying the installer until the helper is known to run")
    func installerButton() {
        #expect(RelayServerSetupView.installerButton(isDelivering: false) == .primary)
        #expect(RelayServerSetupView.installerButton(isDelivering: true) == .neutral)
    }

    @Test("The component gallery shows every piece")
    func inTheGallery() throws {
        let source = try ComponentGalleryTests.source("Views/VaultListComponents.swift")
        let gallery = try ComponentGalleryTests.source("App/ComponentGalleryLists.swift")
        let views = source.matches(of: /(?m)^struct (\w+)(?:<.+>)?: View \{/).map { String($0.1) }
        let functions = source.matches(of: /(?m)^    (?:static )?func (vaultList\w+)/).map { String($0.1) }
        #expect(views.contains("VaultFlatList") && functions.contains("vaultListNote") && functions.contains("vaultListPrompt"))
        for view in views {
            #expect(gallery.contains(try Regex("\\b\(view)( \\{|\\()")), "\(view) is not in the gallery")
        }
        for function in functions {
            #expect(gallery.contains(".\(function)("), "\(function) is not in the gallery")
        }
    }
}
