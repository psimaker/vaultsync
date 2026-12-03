import Foundation
import Testing
@testable import VaultSync

/// #320: a share's folder on this iPhone is named by the vault's label
/// without what hides, by the vault's ID where nothing is left, and at most
/// 143 bytes long, cut between two characters (decision 089 point 8). The
/// accept and the preview decide in one place (`sharePlacement`), so the
/// preview is the accept's own decision.
///
/// Every hidden character here is built from its scalar value, so none is
/// typed into this file, and folder names are compared scalar by scalar:
/// Swift's `==` on strings is canonical equivalence.
@MainActor
@Suite("A share's folder is named by the cleaned label (#320)", .serialized)
final class Issue320ShareFolderNameTests {

    private let sandbox: URL

    init() throws {
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("issue320-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: sandbox)
    }

    /// `…/Containers/Data/Application/<UUID>/Documents` — what the picker
    /// returns for "On My iPhone" → "Obsidian".
    private func makeAppDocumentsRoot() throws -> URL {
        let root = sandbox
            .appendingPathComponent("Containers/Data/Application/\(UUID().uuidString)/Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func destination(
        root: URL,
        label: String,
        folderID: String = "issue320-\(UUID().uuidString)",
        folders: [SyncthingManager.FolderInfo] = []
    ) -> ShareTargetDecision? {
        let vaultManager = VaultManager()
        vaultManager._testSetAccess(accessible: true, detectedVaults: [], obsidianDirectoryURL: root)
        let syncthingManager = SyncthingManager()
        syncthingManager._testSetFolders(folders)
        return vaultManager.previewShareDestination(
            folderID: folderID,
            label: label,
            syncthingManager: syncthingManager
        )
    }

    private func child(_ root: URL, _ name: String) -> ShareTargetDecision {
        .path((root.path as NSString).appendingPathComponent(name))
    }

    /// The path of a decision, scalar by scalar; nil for any other decision.
    private func scalars(_ decision: ShareTargetDecision?) -> [UInt32]? {
        guard case .path(let path) = decision else { return nil }
        return path.unicodeScalars.map(\.value)
    }

    /// Text from Unicode scalar values.
    private func text(_ values: UInt32...) -> String {
        var view = String.UnicodeScalarView()
        for value in values {
            view.append(Unicode.Scalar(value)!)
        }
        return String(view)
    }

    /// A label as it can be read in a failure: every scalar outside ASCII
    /// as U+XXXX.
    private func shown(_ label: String) -> String {
        label.unicodeScalars.map {
            $0.isASCII ? String($0) : String(format: "U+%04X", $0.value)
        }.joined()
    }

    @Test("What hides never reaches the folder's name")
    func whatHidesNeverReachesTheFolderName() throws {
        let root = try makeAppDocumentsRoot()
        let cases: [(label: String, folder: String)] = [
            ("Notes" + text(0x200B), "Notes"),       // zero-width space
            (text(0x202E) + "Home", "Home"),         // reverses what follows
            ("a" + text(0x2028) + "b", "ab"),        // line separator
            (text(0xFEFF) + "Journal", "Journal"),   // byte order mark
            ("Work" + text(0x200E), "Work"),         // direction mark
            (text(0x9B) + "31mRed", "31mRed"),       // starts a terminal sequence
        ]
        for c in cases {
            #expect(
                scalars(destination(root: root, label: c.label)) == scalars(child(root, c.folder)),
                "label \(shown(c.label))"
            )
        }
    }

    @Test("A label with nothing but what hides names the folder by the vault's ID")
    func aLabelOfHiddenCharactersNamesTheFolderByTheID() throws {
        let root = try makeAppDocumentsRoot()
        let id = "issue320-\(UUID().uuidString.prefix(8))"
        for label in [text(0x200B), text(0x200E, 0x202E), " " + text(0x200D) + " "] {
            #expect(
                scalars(destination(root: root, label: label, folderID: id)) == scalars(child(root, id)),
                "label \(shown(label))"
            )
        }
    }

    @Test("A label that leaves no folder of its own is refused under its cleaned name, unless its earlier folder lies there")
    func aLabelOfADotIsRefusedUnderItsCleanedName() throws {
        let root = try makeAppDocumentsRoot()
        let dot = "." + text(0x200E)
        #expect(destination(root: root, label: dot) == .refused(message: L10n.fmt("Invalid folder name: '%@'", ".")))
        #expect(destination(root: root, label: ".." + text(0x202E)) == .refused(message: L10n.fmt("Invalid folder name: '%@'", "..")))
        // A vault an earlier VaultSync accepted under the label as sent goes
        // back to that folder: it is looked for before the name is checked.
        try FileManager.default.createDirectory(at: root.appendingPathComponent(dot, isDirectory: true), withIntermediateDirectories: false)
        #expect(scalars(destination(root: root, label: dot)) == scalars(child(root, dot)))
    }

    @Test("A long label is cut to 143 bytes between two characters, never ending in a space")
    func aLongLabelIsCutTo143Bytes() throws {
        let root = try makeAppDocumentsRoot()
        let cases: [(label: String, folder: String)] = [
            // Past the 255 a folder's name may have.
            (String(repeating: "n", count: 300), String(repeating: "n", count: 143)),
            // Three bytes each: 47 fit.
            (String(repeating: "笔", count: 64), String(repeating: "笔", count: 47)),
            // The cut falls right after a space.
            (String(repeating: "n", count: 142) + " " + String(repeating: "m", count: 10), String(repeating: "n", count: 142)),
            // The cut falls between a letter and its accent: the letter goes
            // with it.
            (String(repeating: "n", count: 142) + "e" + text(0x301), String(repeating: "n", count: 142)),
        ]
        for c in cases {
            #expect(
                scalars(destination(root: root, label: c.label)) == scalars(child(root, c.folder)),
                "label of \(c.label.utf8.count) bytes"
            )
        }
    }

    @Test("The disk refuses a folder named by a 300-letter label and takes the share's folder")
    func theDiskTakesTheSharesFolder() throws {
        let root = try makeAppDocumentsRoot()
        let label = String(repeating: "n", count: 300)
        #expect(throws: (any Error).self) {
            try FileManager.default.createDirectory(
                atPath: (root.path as NSString).appendingPathComponent(label),
                withIntermediateDirectories: false
            )
        }
        guard case .path(let path) = destination(root: root, label: label) else {
            Issue.record("no folder for a 300-letter label")
            return
        }
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    }

    @Test("A label and the same label with a hidden character name one folder")
    func aLabelWithAHiddenCharacterNamesTheSameFolder() throws {
        let root = try makeAppDocumentsRoot()
        let plain = scalars(destination(root: root, label: "Notes"))
        // Inside the name, where no trim reaches; and at its end, a
        // direction mark and an isolate around it.
        for label in ["No" + text(0x200B) + "tes", "Notes" + text(0x200E), text(0x2066) + "Notes" + text(0x2069)] {
            #expect(scalars(destination(root: root, label: label)) == plain, "label \(shown(label))")
        }
    }

    @Test("What a name is written with stays, and the rules that came before still hold")
    func whatANameIsWrittenWithStays() throws {
        let root = try makeAppDocumentsRoot()
        let scotland = text(0x1F3F4, 0xE0067, 0xE0062, 0xE0073, 0xE0063, 0xE0074, 0xE007F)
        let cases: [(label: String, folder: String)] = [
            ("a" + text(0x200D) + "b", "a" + text(0x200D) + "b"),
            ("x" + text(0x200C) + "y", "x" + text(0x200C) + "y"),
            ("Trip " + scotland, "Trip " + scotland),
            ("Work/Private", "Work-Private"),
            ("Work:Private", "Work-Private"),
            ("  Notes  ", "Notes"),
            (String(repeating: "n", count: 143), String(repeating: "n", count: 143)),
        ]
        for c in cases {
            #expect(
                scalars(destination(root: root, label: c.label)) == scalars(child(root, c.folder)),
                "label \(shown(c.label))"
            )
        }
    }
}

/// #320: the rule's steps, the earlier rule frozen, and the way back to the
/// folder an earlier VaultSync named for a vault (decision 089 point 8).
@MainActor
@Suite("A vault accepted again goes back to its folder (#320)", .serialized)
final class Issue320ShareFolderNameGoingBackTests {

    private let sandbox: URL

    init() throws {
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("issue320-back-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: sandbox)
    }

    private func makeAppDocumentsRoot() throws -> URL {
        let root = sandbox
            .appendingPathComponent("Containers/Data/Application/\(UUID().uuidString)/Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func text(_ values: UInt32...) -> String {
        var view = String.UnicodeScalarView()
        for value in values {
            view.append(Unicode.Scalar(value)!)
        }
        return String(view)
    }

    private func path(_ root: URL, _ name: String) -> String {
        (root.path as NSString).appendingPathComponent(name)
    }

    private func makeFolder(_ root: URL, _ name: String, withNote: Bool) throws {
        let folder = URL(fileURLWithPath: path(root, name), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        if withNote {
            try Data("# Note\n".utf8).write(to: folder.appendingPathComponent("Note.md"))
        }
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    private func preview(
        root: URL,
        folderID: String,
        label: String,
        folders: [SyncthingManager.FolderInfo] = []
    ) -> ShareTargetDecision? {
        let vaultManager = VaultManager()
        vaultManager._testSetAccess(accessible: true, detectedVaults: [], obsidianDirectoryURL: root)
        let syncthingManager = SyncthingManager()
        syncthingManager._testSetFolders(folders)
        return vaultManager.previewShareDestination(folderID: folderID, label: label, syncthingManager: syncthingManager)
    }

    /// The decision's path and target, scalar by scalar: Swift's `==` on
    /// strings is canonical equivalence.
    private func scalars(_ decision: ShareTargetDecision?) -> [[UInt32]]? {
        switch decision {
        case .path(let path):
            return [path.unicodeScalars.map(\.value)]
        case .requiresMergeConfirmation(let path, let targetName):
            return [path.unicodeScalars.map(\.value), targetName.unicodeScalars.map(\.value)]
        default:
            return nil
        }
    }

    private func newID() -> String { "issue320-\(UUID().uuidString)" }

    private func otherVault(at path: String) -> SyncthingManager.FolderInfo {
        SyncthingManager.FolderInfo(id: newID(), label: "Other", path: path, type: "sendreceive", paused: false, deviceIDs: [])
    }

    /// A label whose name differs between the two rules: a zero-width space
    /// inside the name, which the earlier rule's trim never reached.
    private var label: String { "No" + text(0x200B) + "tes" }
    private var earlierName: String { "No" + text(0x200B) + "tes" }
    private let ruleName = "Notes"

    @Test("The rule cleans, replaces separators, cuts, and names the folder by the ID where nothing is left")
    func theRulesSteps() {
        let id = "abcde-12345"
        #expect(VaultManager.shareFolderName(folderID: id, label: "  Work/Private " + text(0x200E)).unicodeScalars.elementsEqual("Work-Private".unicodeScalars))
        #expect(VaultManager.shareFolderName(folderID: id, label: "") == id)
        #expect(VaultManager.shareFolderName(folderID: id, label: text(0x200B, 0x202E)) == id)
        // Nothing left once cut: 48 joiners and a letter. The ID, not a
        // refusal (decision 089 point 8).
        #expect(VaultManager.shareFolderName(folderID: id, label: String(repeating: text(0x200D), count: 48) + "x") == id)
        // The ID takes the same steps.
        #expect(VaultManager.shareFolderName(folderID: "ab" + text(0x200B) + "c", label: "").unicodeScalars.elementsEqual("abc".unicodeScalars))
        // The steps in this order: cleaned before the separators, cut last.
        let order = VaultManager.shareFolderName(
            folderID: id,
            label: "a/b",
            clean: { "clean(" + $0 + ")" },
            cut: { "cut(" + $0 + ")" }
        )
        #expect(order == "cut(clean(a-b))")
    }

    @Test("The earlier rule is frozen as it was before #320")
    func theEarlierRuleIsFrozen() {
        let id = "abcde-12345"
        let long = String(repeating: "n", count: 300)
        var cases: [(label: String, name: String)] = [
            ("Notes", "Notes"),
            ("Work/Private", "Work-Private"),
            ("a:b", "a-b"),
            ("a" + text(0x0) + "b", "a-b"),
            ("  Notes \n", "Notes"),
            ("No" + text(0x200B) + "tes", "No" + text(0x200B) + "tes"),
            (text(0x202E) + "Home", text(0x202E) + "Home"),
            (long, long),
            ("", id),
            // Trimmed only at the ends: inside, a space or a line end stays.
            ("Work" + text(0x3000) + "Notes", "Work" + text(0x3000) + "Notes"),
            ("Work" + text(0x2028) + "Notes", "Work" + text(0x2028) + "Notes"),
        ]
        // Each space and line end the trim takes at the ends today
        // (Foundation's whitespacesAndNewlines, measured on 2026-12-03). The
        // set belongs to the system: if it changes, a vault from before
        // would no longer find its folder, and this fails.
        let trimmed: [UInt32] = [
            0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0x85, 0xA0, 0x1680,
            0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200A, 0x200B,
            0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
        ]
        for value in trimmed {
            cases.append((text(value) + "Notes" + text(value), "Notes"))
        }
        // And what it leaves at the ends, though it draws nothing.
        for value: UInt32 in [0x180E, 0x200C, 0x200D, 0x200E, 0x200F, 0x202E, 0x2060, 0xFEFF] {
            cases.append((text(value) + "Notes" + text(value), text(value) + "Notes" + text(value)))
        }
        for c in cases {
            #expect(
                VaultManager.shareFolderNameBefore320(folderID: id, label: c.label).unicodeScalars.elementsEqual(c.name.unicodeScalars),
                "label \(c.label.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: " "))"
            )
        }
    }

    @Test("The earlier folder with files: back to it, at the merge question; the automatic pass accepts nothing")
    func theEarlierFolderWithFiles() throws {
        let root = try makeAppDocumentsRoot()
        try makeFolder(root, earlierName, withNote: true)
        let id = newID()

        #expect(scalars(preview(root: root, folderID: id, label: label))
            == scalars(.requiresMergeConfirmation(path: path(root, earlierName), targetName: earlierName)))

        // What the automatic pass runs: an accept without the person's yes.
        let vaultManager = VaultManager()
        vaultManager._testSetAccess(accessible: true, detectedVaults: [], obsidianDirectoryURL: root)
        let outcome = vaultManager.acceptPendingShare(
            folder: SyncthingManager.PendingFolderInfo(id: id, label: label, offeredBy: []),
            syncthingManager: SyncthingManager(),
            mergeConfirmed: false
        )
        guard case .needsMergeConfirmation(let targetName) = outcome else {
            Issue.record("expected the merge question, got \(outcome)")
            return
        }
        #expect(targetName.unicodeScalars.elementsEqual(earlierName.unicodeScalars))
        #expect(!exists(path(root, ruleName)))
    }

    @Test("The earlier folder empty: back to it")
    func theEarlierFolderEmpty() throws {
        let root = try makeAppDocumentsRoot()
        try makeFolder(root, earlierName, withNote: false)
        #expect(scalars(preview(root: root, folderID: newID(), label: label)) == scalars(.path(path(root, earlierName))))
    }

    @Test("Both folders there: back to the earlier folder, never to the look-alike")
    func bothFolders() throws {
        // The earlier name is the label exactly as sent; the rule's name is
        // shared by every label that looks the same, so a folder under it is
        // more likely another vault's, and the person cannot tell the two
        // names apart at the merge question.
        let root = try makeAppDocumentsRoot()
        try makeFolder(root, earlierName, withNote: true)
        try makeFolder(root, ruleName, withNote: false)
        #expect(scalars(preview(root: root, folderID: newID(), label: label))
            == scalars(.requiresMergeConfirmation(path: path(root, earlierName), targetName: earlierName)))

        try Data("# Note\n".utf8).write(to: URL(fileURLWithPath: path(root, ruleName)).appendingPathComponent("Note.md"))
        #expect(scalars(preview(root: root, folderID: newID(), label: label))
            == scalars(.requiresMergeConfirmation(path: path(root, earlierName), targetName: earlierName)))

        // The earlier folder empty: accepted there, beside the look-alike.
        try FileManager.default.removeItem(atPath: path(root, earlierName))
        try makeFolder(root, earlierName, withNote: false)
        #expect(scalars(preview(root: root, folderID: newID(), label: label)) == scalars(.path(path(root, earlierName))))
    }

    @Test("Neither folder there: the rule's name")
    func neitherFolder() throws {
        let root = try makeAppDocumentsRoot()
        #expect(scalars(preview(root: root, folderID: newID(), label: label)) == scalars(.path(path(root, ruleName))))
    }

    @Test("Another vault syncs under the rule's name: back to the earlier folder, not to a numbered new one")
    func anotherVaultUnderTheRulesName() throws {
        let root = try makeAppDocumentsRoot()
        try makeFolder(root, ruleName, withNote: true)
        try makeFolder(root, earlierName, withNote: true)
        let other = otherVault(at: path(root, ruleName))
        #expect(scalars(preview(root: root, folderID: newID(), label: label, folders: [other]))
            == scalars(.requiresMergeConfirmation(path: path(root, earlierName), targetName: earlierName)))
        // Without the earlier folder: the numbered name, as for any two
        // labels alike.
        try FileManager.default.removeItem(atPath: path(root, earlierName))
        #expect(scalars(preview(root: root, folderID: newID(), label: label, folders: [other]))
            == scalars(.path(path(root, ruleName + " (2)"))))
    }

    @Test("Another vault syncs in the earlier rule's folder: a new share takes the rule's name")
    func anotherVaultInTheEarlierFolder() throws {
        let root = try makeAppDocumentsRoot()
        try makeFolder(root, earlierName, withNote: true)
        let other = otherVault(at: path(root, earlierName))
        #expect(scalars(preview(root: root, folderID: newID(), label: label, folders: [other])) == scalars(.path(path(root, ruleName))))
    }

    @Test("A label past 143 bytes goes back to its whole-name folder")
    func aLongLabelGoesBackToItsFolder() throws {
        let root = try makeAppDocumentsRoot()
        let long = String(repeating: "n", count: 200)
        try makeFolder(root, long, withNote: true)
        #expect(scalars(preview(root: root, folderID: newID(), label: long))
            == scalars(.requiresMergeConfirmation(path: path(root, long), targetName: long)))
        try FileManager.default.removeItem(atPath: path(root, long))
        #expect(scalars(preview(root: root, folderID: newID(), label: long))
            == scalars(.path(path(root, String(repeating: "n", count: 143)))))
    }
}

extension EngineBridgeSuites {
    /// #320 through every layer: the folder a real accept makes and the
    /// label it stores — on this iPhone a vault's label is its folder's
    /// name — and a vault removed and accepted again, which goes back to its
    /// folder from before #320 beside a look-alike.
    @Suite("A real accept names the folder and the label by the cleaned label (#320)")
    struct Issue320AcceptThroughTheBridgeTests {

        private struct BridgeFolder: Decodable {
            let id: String
            let label: String
            let path: String
        }

        private func configured(_ folderID: String) -> BridgeFolder? {
            let data = Data(SyncBridgeService.getFoldersJSON().utf8)
            let folders = (try? JSONDecoder().decode([BridgeFolder].self, from: data)) ?? []
            return folders.first { $0.id == folderID }
        }

        private func text(_ values: UInt32...) -> String {
            var view = String.UnicodeScalarView()
            for value in values {
                view.append(Unicode.Scalar(value)!)
            }
            return String(view)
        }

        @MainActor
        @Test("A label with a hidden character: folder and label without it; a vault under its earlier name: back to that folder, under that name")
        func acceptsNameFolderAndLabel() async throws {
            TestSupport.resetSyncthingState()
            BackgroundSyncService.lifecycleLock.withLock { $0.releaseForeground() }
            #expect(SyncBridgeService.startSyncthing(configDir: TestSupport.syncthingConfigPath()) == nil)

            let syncthingManager = SyncthingManager()
            #expect(syncthingManager.adoptRunningEngine())

            let fresh = "issue320-\(UUID().uuidString)"
            let back = "issue320-\(UUID().uuidString)"
            let sandbox = FileManager.default.temporaryDirectory
                .appendingPathComponent("issue320-engine-\(UUID().uuidString)", isDirectory: true)
            defer {
                syncthingManager.stop()
                TestSupport.resetSyncthingState()
                FolderPathReconciler.removeRel(forFolder: fresh)
                FolderPathReconciler.removeRel(forFolder: back)
                try? FileManager.default.removeItem(at: sandbox)
            }

            let root = sandbox
                .appendingPathComponent("Containers/Data/Application/\(UUID().uuidString)/Documents", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let vaultManager = VaultManager()
            vaultManager._testSetAccess(accessible: true, detectedVaults: [], obsidianDirectoryURL: root)

            // A zero-width space inside the label.
            let outcome = vaultManager.acceptPendingShare(
                folder: SyncthingManager.PendingFolderInfo(id: fresh, label: "No" + text(0x200B) + "tes", offeredBy: []),
                syncthingManager: syncthingManager,
                mergeConfirmed: false
            )
            #expect(outcome == .accepted)
            let notes = root.appendingPathComponent("Notes", isDirectory: true)
            try #require(await TestSupport.waitForFolderMarker(folderID: fresh, in: notes))
            let freshFolder = try #require(configured(fresh))
            #expect(FolderPathReconciler.canonical(freshFolder.path) == FolderPathReconciler.canonical(notes.path))
            #expect(freshFolder.label.unicodeScalars.elementsEqual("Notes".unicodeScalars))

            // A vault an earlier VaultSync accepted: its folder lies under the
            // label as sent, here empty, and none under the rule's name.
            let earlierName = "Jour" + text(0x200B) + "nal"
            let earlier = root.appendingPathComponent(earlierName, isDirectory: true)
            try FileManager.default.createDirectory(at: earlier, withIntermediateDirectories: false)
            let backOutcome = vaultManager.acceptPendingShare(
                folder: SyncthingManager.PendingFolderInfo(id: back, label: earlierName, offeredBy: []),
                syncthingManager: syncthingManager,
                mergeConfirmed: false
            )
            #expect(backOutcome == .accepted)
            try #require(await TestSupport.waitForFolderMarker(folderID: back, in: earlier))
            let backFolder = try #require(configured(back))
            #expect(FolderPathReconciler.canonical(backFolder.path).unicodeScalars
                .elementsEqual(FolderPathReconciler.canonical(earlier.path).unicodeScalars))
            #expect(backFolder.label.unicodeScalars.elementsEqual(earlierName.unicodeScalars))
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Journal").path))
        }

        @MainActor
        @Test("A vault from before #320, removed and accepted again: back to its folder beside a look-alike, and the engine syncs it")
        func aVaultRemovedAndAcceptedAgainGoesBack() async throws {
            TestSupport.resetSyncthingState()
            BackgroundSyncService.lifecycleLock.withLock { $0.releaseForeground() }
            #expect(SyncBridgeService.startSyncthing(configDir: TestSupport.syncthingConfigPath()) == nil)

            let syncthingManager = SyncthingManager()
            #expect(syncthingManager.adoptRunningEngine())

            let folderID = "issue320-\(UUID().uuidString)"
            let sandbox = FileManager.default.temporaryDirectory
                .appendingPathComponent("issue320-again-\(UUID().uuidString)", isDirectory: true)
            defer {
                syncthingManager.stop()
                TestSupport.resetSyncthingState()
                FolderPathReconciler.removeRel(forFolder: folderID)
                try? FileManager.default.removeItem(at: sandbox)
            }

            let root = sandbox
                .appendingPathComponent("Containers/Data/Application/\(UUID().uuidString)/Documents", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let vaultManager = VaultManager()
            vaultManager._testSetAccess(accessible: true, detectedVaults: [], obsidianDirectoryURL: root)

            // The vault syncs in its folder under the label as sent, as an
            // earlier VaultSync accepted it, with a note in its index and the
            // bridge's record of the directory it syncs in.
            let label = "Jour" + text(0x200B) + "nal"
            let own = root.appendingPathComponent(label, isDirectory: true)
            try FileManager.default.createDirectory(at: own, withIntermediateDirectories: false)
            let share = SyncthingManager.PendingFolderInfo(id: folderID, label: label, offeredBy: [])
            #expect(vaultManager.acceptPendingShare(folder: share, syncthingManager: syncthingManager, mergeConfirmed: false) == .accepted)
            try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: own))
            try Data("# Day one\n".utf8).write(to: own.appendingPathComponent("day-one.md"))
            #expect(await scanned(folderID, files: 1))
            SyncBridgeService.noteFolderStorage()

            // Beside it, a folder under the rule's name that looks the same:
            // another vault's, or one made by hand.
            let lookAlike = root.appendingPathComponent("Journal", isDirectory: true)
            try FileManager.default.createDirectory(at: lookAlike, withIntermediateDirectories: false)
            try Data("# Someone else\n".utf8).write(to: lookAlike.appendingPathComponent("other.md"))

            // Removed, the way the app's texts send people, and accepted
            // again: the merge question names its own folder, and the yes
            // takes it back there.
            #expect(syncthingManager.removeFolder(id: folderID) == nil)
            #expect(configured(folderID) == nil)
            let asked = vaultManager.acceptPendingShare(folder: share, syncthingManager: syncthingManager, mergeConfirmed: false)
            guard case .needsMergeConfirmation(let targetName) = asked else {
                Issue.record("expected the merge question, got \(asked)")
                return
            }
            #expect(targetName.unicodeScalars.elementsEqual(label.unicodeScalars))
            #expect(vaultManager.acceptPendingShare(folder: share, syncthingManager: syncthingManager, mergeConfirmed: true) == .accepted)
            try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: own))
            let again = try #require(configured(folderID))
            #expect(FolderPathReconciler.canonical(again.path).unicodeScalars
                .elementsEqual(FolderPathReconciler.canonical(own.path).unicodeScalars))
            #expect(again.label.unicodeScalars.elementsEqual(label.unicodeScalars))

            // The engine syncs it there and never refuses the folder as
            // another directory, on its first scans or after a reconcile.
            #expect(await scanned(folderID, files: 1))
            SyncBridgeService.noteFolderStorage()
            #expect(await scanned(folderID, files: 1))

            // The look-alike is untouched.
            let lookAlikeEntries = try FileManager.default.contentsOfDirectory(atPath: lookAlike.path)
            #expect(lookAlikeEntries == ["other.md"])
        }

        /// Rescans until the engine is idle without an error and its index
        /// holds `files` files. False if it never is, or if it refuses the
        /// folder as another directory on the way.
        @MainActor
        private func scanned(_ folderID: String, files: Int) async -> Bool {
            for _ in 0..<150 {
                _ = SyncBridgeService.rescanFolder(folderID: folderID)
                if let status = SyncBridgeService.getFolderStatus(folderID: folderID) {
                    if status.errorReason == "folder_not_its_directory" {
                        Issue.record("the engine refused the folder as another directory")
                        return false
                    }
                    if status.state == "idle", status.errorReason == nil, status.localFiles == files {
                        return true
                    }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return false
        }
    }
}
