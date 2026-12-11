import Foundation
import Testing
@testable import VaultSync

/// The steps on three cards end in deleting a folder, or restoring an older
/// copy over one, that can hold the only copy of a note or another text of
/// it (#598). Each card says to copy those notes over, keeping both
/// versions, before anything is deleted or restored, and only once the
/// vault's notes have arrived in its folder, in every language.
/// The English text is taken from where the app builds the card, then
/// looked up in each language's table.
@Suite("Card steps keep every note before anything is deleted or restored (#598)")
struct Issue598CardStepsTests {

    struct Language: Sendable, CustomTestStringConvertible {
        let code: String
        /// The notes whose text differs from the other folder's.
        let textDiffers: String
        /// The notes written or changed since a clean copy was made.
        let writtenSince: String
        let bothVersions: String
        let delete: [String]
        let restore: String
        /// The wait until the vault's notes have arrived in its folder.
        let arrived: String
        /// Copying the notes set aside back into the vaults.
        let copyBack: String
        var testDescription: String { code }
    }

    static let languages = [
        Language(code: "en", textDiffers: "every note whose text differs", writtenSince: "written or changed since", bothVersions: "both versions", delete: ["delete"], restore: "restore", arrived: "have arrived", copyBack: "back into"),
        Language(code: "de", textDiffers: "jede Notiz, deren Text abweicht", writtenSince: "geschrieben oder geändert", bothVersions: "beide Fassungen", delete: ["lösch"], restore: "wieder her", arrived: "angekommen", copyBack: "zurück in"),
        Language(code: "es", textDiffers: "cada nota cuyo texto sea distinto", writtenSince: "escrita o modificada", bothVersions: "ambas versiones", delete: ["borra", "bórra"], restore: "restaura", arrived: "hayan llegado", copyBack: "de vuelta"),
        Language(code: "zh-Hans", textDiffers: "文本不同的每条笔记", writtenSince: "写下或更改", bothVersions: "两个版本", delete: ["删除"], restore: "恢复", arrived: "到达", copyBack: "复制回"),
    ]

    /// Where the first of `markers` stands in `text`.
    private static func position(of markers: [String], in text: String) -> String.Index? {
        markers.compactMap { text.range(of: $0, options: .caseInsensitive)?.lowerBound }.min()
    }

    /// The card the app builds for these folders, paused as the startup
    /// check leaves them.
    @MainActor
    private static func card(
        _ kind: SyncthingManager.SyncIssueItem.Kind,
        folders: [(id: String, path: String)]
    ) throws -> SyncthingManager.SyncIssueItem {
        let manager = SyncthingManager()
        manager._testSetFolders(folders.map { folder in
            SyncthingManager.FolderInfo(id: folder.id, label: folder.id, path: folder.path, type: "sendreceive", paused: true, deviceIDs: [])
        })
        return try #require(manager.unresolvedIssues.first { $0.kind == kind })
    }

    private static func text(_ englishKey: String, in language: Language) throws -> String {
        let strings = try TestSupport.localizedStrings(language.code)
        return try #require(strings[englishKey], "\(language.code) has no text for: \(englishKey)")
    }

    @MainActor
    @Test("One vault nested inside another: the leftover copy's notes are copied over, both versions kept, before it is deleted", arguments: languages)
    func nestedCardKeepsNotesBeforeTheLeftoverIsDeleted(language: Language) throws {
        let card = try Self.card(.nestedFolders, folders: [
            (id: "outer", path: "/Obsidian/Outer"),
            (id: "inner", path: "/Obsidian/Outer/Inner"),
        ])
        let text = try Self.text(card.remediation, in: language)
        let arrived = try #require(Self.position(of: [language.arrived], in: text), "\(language.code): \(text)")
        let keep = try #require(Self.position(of: [language.textDiffers], in: text), "\(language.code): \(text)")
        let delete = try #require(Self.position(of: language.delete, in: text), "\(language.code): \(text)")
        #expect(arrived < keep, "\(language.code): \(text)")
        #expect(keep < delete, "\(language.code): \(text)")
        #expect(text.contains(language.bothVersions), "\(language.code): \(text)")
    }

    @MainActor
    @Test("Two vaults sharing one folder: notes written since the clean copy are set aside before it is restored, and go back once the vault's notes have arrived", arguments: languages)
    func sharedFolderCardKeepsNotesBeforeARestore(language: Language) throws {
        let card = try Self.card(.pathCollision, folders: [
            (id: "first", path: "/Obsidian/Notes"),
            (id: "second", path: "/Obsidian/Notes"),
        ])
        let text = try Self.text(card.remediation, in: language)
        let keep = try #require(Self.position(of: [language.writtenSince], in: text), "\(language.code): \(text)")
        let restore = try #require(Self.position(of: [language.restore], in: text), "\(language.code): \(text)")
        #expect(keep < restore, "\(language.code): \(text)")
        // The notes set aside go back only once the vault's notes have
        // arrived in its new folder, as on the other two cards.
        let arrived = try #require(Self.position(of: [language.arrived], in: text), "\(language.code): \(text)")
        let copyBack = try #require(Self.position(of: [language.copyBack], in: text), "\(language.code): \(text)")
        #expect(restore < arrived, "\(language.code): \(text)")
        #expect(arrived < copyBack, "\(language.code): \(text)")
        #expect(text.contains(language.bothVersions), "\(language.code): \(text)")
    }

    @Test("A different folder in the vault's place: every note whose text differs is copied over, both versions kept, before it is deleted", arguments: languages)
    func differentFolderCardKeepsNotesWhoseTextDiffers(language: Language) throws {
        let text = try Self.text(SyncUserError.folderNotItsDirectory().message, in: language)
        let arrived = try #require(Self.position(of: [language.arrived], in: text), "\(language.code): \(text)")
        let keep = try #require(Self.position(of: [language.textDiffers], in: text), "\(language.code): \(text)")
        let delete = try #require(Self.position(of: language.delete, in: text), "\(language.code): \(text)")
        #expect(arrived < keep, "\(language.code): \(text)")
        #expect(keep < delete, "\(language.code): \(text)")
        #expect(text.contains(language.bothVersions), "\(language.code): \(text)")
    }

    @MainActor
    @Test("The design preview shows both cards", arguments: [
        ("shared-folder", SyncthingManager.SyncIssueItem.Kind.pathCollision),
        ("nested-vault", SyncthingManager.SyncIssueItem.Kind.nestedFolders),
    ])
    func designPreviewShowsTheCard(screen: String, kind: SyncthingManager.SyncIssueItem.Kind) throws {
        #expect(DesignPreviewFixture.Screen(rawValue: screen) != nil)
        // The fixture reads the screen from the standard defaults; a value
        // stored there before the test is put back after it.
        let defaults = UserDefaults.standard
        let key = "design-preview-screen"
        let stored = defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[key]
        defaults.set(screen, forKey: key)
        defer {
            if let stored {
                defaults.set(stored, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        let manager = SyncthingManager()
        DesignPreviewFixture.seed(syncthingManager: manager, vaultManager: VaultManager())
        #expect(manager.unresolvedIssues.contains { $0.kind == kind })
    }
}
