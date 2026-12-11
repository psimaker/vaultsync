import Foundation
import Testing

/// A removed vault is offered again under Pending Shares once the removal is
/// through, while the device that shares it is connected (#341). No text
/// between the removal and the accept sends people to restart VaultSync.
@Suite("Remove a vault and accept it again: no text says to restart VaultSync in between (#341)")
struct Issue341NoRestartBeforeAcceptTests {
    private struct Language {
        let code: String
        /// How the language writes the step that removes the vault.
        let remove: String
        /// How it names Pending Shares, where the share is accepted again.
        let pendingShares: String
        /// How it names the restart: the app switcher, the wait before it,
        /// and opening VaultSync again.
        let restart: [String]
    }

    private static let languages = [
        Language(code: "en", remove: "remov", pendingShares: "Pending Shares", restart: ["app switcher", "ten seconds", "open it again", "reopen"]),
        Language(code: "de", remove: "entfern", pendingShares: "„Ausstehende Freigaben“", restart: ["App-Umschalter", "zehn Sekunden", "öffne es erneut"]),
        Language(code: "es", remove: "elimina", pendingShares: "\"Comparticiones pendientes\"", restart: ["selector de aplicaciones", "selector de apps", "diez segundos", "vuelve a abrirla"]),
        Language(code: "zh-Hans", remove: "移除", pendingShares: "“待处理共享”", restart: ["应用切换器", "十秒", "重新打开"]),
    ]

    /// The question every removal passes, and the notice left once the vaults
    /// of a folder that is not Obsidian's own were removed.
    static let removalQuestion = "“%@” will stop syncing on this iPhone. Files already on your other devices are not deleted. To sync it here again later, accept it under Pending Shares once it shows there."
    static let noticeAfterTheRemoval = "Tap Select Obsidian's Folder. In the picker, tap Browse at the bottom, then \"On My iPhone\" → \"Obsidian\", and tap Open there, without opening one of your vaults. If two folders there are named \"Obsidian\", Obsidian's own is the one that holds the vault you created in Obsidian on this iPhone, and it may carry Obsidian's icon; the other was made by hand. If no \"Obsidian\" there holds a vault you created in Obsidian on this iPhone, open Obsidian and create one with \"Store in iCloud\" turned off first. After that, accept the vaults you stopped syncing here under Pending Shares once they show there."

    private static func expectNoRestart(
        _ text: String,
        _ language: Language,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for term in language.restart {
            #expect(
                !text.localizedCaseInsensitiveContains(term),
                "\(language.code) names \"\(term)\" in: \(text)",
                sourceLocation: sourceLocation
            )
        }
    }

    @Test("Every text that removes a vault and accepts it under Pending Shares names no restart, in every language")
    func removeThenAccept() throws {
        let english = try TestSupport.localizedStrings("en")
        // Picked by what the English key says, so a text added later with
        // the same two steps is held to the same rule.
        let keys = english.keys.filter {
            $0.contains("Pending Shares") && $0.lowercased().contains("remov")
        }
        #expect(keys.count >= 13)

        for language in Self.languages {
            let table = try TestSupport.localizedStrings(language.code)
            for key in keys {
                let text = try #require(table[key], "\(language.code) has no text for: \(key)")
                let remove = try #require(
                    text.range(of: language.remove, options: .caseInsensitive),
                    "\(language.code) does not remove the vault in: \(text)"
                )
                #expect(
                    text.range(of: language.pendingShares, range: remove.upperBound..<text.endIndex) != nil,
                    "\(language.code) does not accept under Pending Shares after the removal in: \(text)"
                )
                Self.expectNoRestart(text, language)
            }
        }
    }

    @Test("The question before a removal and the notice left after it name no restart", arguments: [removalQuestion, noticeAfterTheRemoval])
    func whereTheRemovalHappens(key: String) throws {
        for language in Self.languages {
            let text = try #require(try TestSupport.localizedStrings(language.code)[key], "\(language.code) has no text for: \(key)")
            #expect(text.contains(language.pendingShares), "\(language.code) does not name Pending Shares in: \(text)")
            Self.expectNoRestart(text, language)
        }
    }
}
