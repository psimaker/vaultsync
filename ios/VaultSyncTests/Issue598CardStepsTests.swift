import Foundation
import Testing
@testable import VaultSync

/// Three cards end in a delete or a restore that can take the only copy of a
/// note (#598): in every language their steps copy such notes over first, and
/// the two released cards say they show only while the folders overlap.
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
        /// What a card calls itself, as the #329 text does.
        let thisMessage: String
        /// The condition the first line of a released card names.
        let condition: String
        /// The folder the different-folder card says to delete last.
        let otherFolder: String
        /// Every word the order of the steps is read from.
        var markers: [String] { [textDiffers, writtenSince, bothVersions, restore, arrived, copyBack] + delete }
        var testDescription: String { code }
    }

    static let languages = [
        Language(code: "en", textDiffers: "every note whose text differs", writtenSince: "written or changed since", bothVersions: "both versions", delete: ["delete"], restore: "restore", arrived: "have arrived", copyBack: "back into", thisMessage: "this message", condition: "only while", otherFolder: "the folder that was in the vault's place"),
        Language(code: "de", textDiffers: "jede Notiz, deren Text abweicht", writtenSince: "geschrieben oder geändert", bothVersions: "beide Fassungen", delete: ["lösch"], restore: "wieder her", arrived: "angekommen", copyBack: "zurück in", thisMessage: "diese Meldung", condition: "nur angezeigt, solange", otherFolder: "den Ordner, der am Platz des Vaults lag"),
        Language(code: "es", textDiffers: "cada nota cuyo texto sea distinto", writtenSince: "escrita o modificada", bothVersions: "ambas versiones", delete: ["borra", "bórra"], restore: "restaura", arrived: "hayan llegado", copyBack: "de vuelta", thisMessage: "este mensaje", condition: "solo se muestra mientras", otherFolder: "la carpeta que estaba en el lugar del Vault"),
        Language(code: "zh-Hans", textDiffers: "文本不同的每条笔记", writtenSince: "写下或更改", bothVersions: "两个版本", delete: ["删除"], restore: "恢复", arrived: "到达", copyBack: "复制回", thisMessage: "此消息", condition: "仅在", otherFolder: "那个文件夹"),
    ]

    /// Where the first of `markers` stands in `text`.
    private static func position(of markers: [String], in text: String) -> String.Index? {
        markers.compactMap { text.range(of: $0, options: .caseInsensitive)?.lowerBound }.min()
    }

    /// The cards the app builds for these folders, paused as the startup
    /// check leaves them.
    @MainActor
    private static func issues(for folders: [(id: String, path: String)]) -> [SyncthingManager.SyncIssueItem] {
        let manager = SyncthingManager()
        manager._testSetFolders(folders.map { folder in
            SyncthingManager.FolderInfo(id: folder.id, label: folder.id, path: folder.path, type: "sendreceive", paused: true, deviceIDs: [])
        })
        return manager.unresolvedIssues
    }

    @MainActor
    private static func card(
        _ kind: SyncthingManager.SyncIssueItem.Kind,
        folders: [(id: String, path: String)]
    ) throws -> SyncthingManager.SyncIssueItem {
        try #require(issues(for: folders).first { $0.kind == kind })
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
        // The sentence before the delete names the vault's folder twice, so
        // the delete names the folder it means.
        #expect(text[delete...].contains(language.otherFolder), "\(language.code): \(text)")
    }

    @MainActor
    @Test("Both released cards say first, on a line of their own, that they show only while the folders overlap", arguments: languages)
    func releasedCardsSayFirstWhileTheyShow(language: Language) throws {
        let cards = [
            try Self.card(.nestedFolders, folders: [
                (id: "outer", path: "/Obsidian/Outer"),
                (id: "inner", path: "/Obsidian/Outer/Inner"),
            ]),
            try Self.card(.pathCollision, folders: [
                (id: "first", path: "/Obsidian/Notes"),
                (id: "second", path: "/Obsidian/Notes"),
            ]),
        ]
        for card in cards {
            let text = try Self.text(card.remediation, in: language)
            let lines = text.components(separatedBy: "\n")
            let first = try #require(lines.first)
            #expect(lines.dropFirst().first?.hasPrefix("1. ") == true, "\(language.code): \(text)")
            #expect(first.range(of: language.thisMessage, options: .caseInsensitive) != nil, "\(language.code): \(text)")
            #expect(first.range(of: language.condition, options: .caseInsensitive) != nil, "\(language.code): \(text)")
            // No step holds the condition's words either.
            #expect(!lines.dropFirst().contains { $0.range(of: language.condition, options: .caseInsensitive) != nil }, "\(language.code): \(text)")
            // The order of the steps is read from these words, so the line
            // before the steps holds none of them.
            #expect(Self.position(of: language.markers, in: first) == nil, "\(language.code): \(text)")
        }
    }

    @MainActor
    @Test("The cards go once the folders no longer overlap, and stay while a third vault still overlaps")
    func cardsShowOnlyWhileTheFoldersOverlap() {
        func shows(_ kind: SyncthingManager.SyncIssueItem.Kind, _ folders: [(id: String, path: String)]) -> Bool {
            Self.issues(for: folders).contains { $0.kind == kind }
        }
        // The inner vault accepted again beside the outer one; with three,
        // the middle one is still inside the outer one.
        #expect(!shows(.nestedFolders, [
            (id: "outer", path: "/Obsidian/Outer"),
            (id: "inner", path: "/Obsidian/Inner"),
        ]))
        #expect(shows(.nestedFolders, [
            (id: "outer", path: "/Obsidian/Outer"),
            (id: "middle", path: "/Obsidian/Outer/Middle"),
            (id: "inner", path: "/Obsidian/Inner"),
        ]))
        // One of two vaults removed from the shared folder, then accepted
        // again in a folder of its own; with three, two still share it.
        #expect(!shows(.pathCollision, [
            (id: "first", path: "/Obsidian/Notes"),
        ]))
        #expect(!shows(.pathCollision, [
            (id: "first", path: "/Obsidian/Notes"),
            (id: "second", path: "/Obsidian/Second"),
        ]))
        #expect(shows(.pathCollision, [
            (id: "first", path: "/Obsidian/Notes"),
            (id: "second", path: "/Obsidian/Notes"),
            (id: "third", path: "/Obsidian/Third"),
        ]))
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
