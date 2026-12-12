import Foundation
import Testing
@testable import VaultSync

/// The folder picker is offered, and a folder other than the selected one is
/// taken, only while no other vault is set up in the selected folder (#310,
/// decision 060). A new selection replaces the one grant those vaults are
/// read through and cuts them off from the folder they live in; the vault
/// card's "Reconnect to Obsidian" opened the picker without that rule. A
/// vault counts unless a look at the disk, made when asking, finds its
/// directory not there — never by its last polled status.
@Suite("The folder picker only while no other vault is set up in the selected folder (#310)")
struct Issue310SelectedFolderVaultsRuleTests {
    private let root = "/vs310/Obsidian"

    private func rule(
        root: String?,
        engineRunning: Bool = true,
        pathsSettled: Bool = true,
        folderListPending: Bool = false,
        folders: [(id: String, path: String)],
        excluding: String? = nil,
        look: (String) -> SyncthingManager.DirectoryLook = { _ in .there }
    ) -> SyncthingManager.SelectedFolderVaults {
        SyncthingManager.vaultsSyncing(
            inSelectedFolder: root,
            engineRunning: engineRunning,
            pathsSettled: pathsSettled,
            folderListPending: folderListPending,
            folders: folders,
            excluding: excluding,
            lookAtDirectory: look,
            canonicalize: { $0 }
        )
    }

    @Test("Nothing selected, or the selected folder cannot be read: nothing is cut off")
    func nothingSelected() {
        // First setup, and an install whose access to the selected folder
        // was lost: whatever the engine says, nothing syncs through a grant
        // that is not there.
        #expect(rule(root: nil, engineRunning: false, pathsSettled: false, folders: []) == .known([]))
        #expect(rule(root: nil, folders: [(id: "a", path: "\(root)/A")]) == .known([]))
    }

    @Test("Without an engine, before the paths settle and before the engine's folder list is in, it cannot be told")
    func unknownStates() {
        let folders = [(id: "a", path: "\(root)/A")]
        #expect(rule(root: root, engineRunning: false, folders: folders) == .unknown)
        #expect(rule(root: root, pathsSettled: false, folders: folders) == .unknown)
        // An empty list read before the engine delivered its own says
        // "nothing syncs here" over vaults that do.
        #expect(rule(root: root, folderListPending: true, folders: []) == .unknown)
        #expect(!SyncthingManager.SelectedFolderVaults.unknown.allowAnotherFolder)
    }

    @Test("Every other vault in the selected folder counts; one whose directory a look finds not there does not")
    func whatCounts() {
        let folders = [
            (id: "own", path: "\(root)/Work"),
            (id: "inside", path: "\(root)/Notes"),
            (id: "whole", path: root),
            (id: "deeper", path: "\(root)/Sub/Deep"),
            (id: "elsewhere", path: "/vs310/Other/Vault"),
            (id: "sibling", path: "\(root)-old/Vault"),
            (id: "gone", path: "\(root)/Gone"),
        ]
        let goneIsNotThere: (String) -> SyncthingManager.DirectoryLook = { $0.hasSuffix("/Gone") ? .notThere : .there }
        #expect(rule(root: root, folders: folders, excluding: "own", look: goneIsNotThere)
            == .known(["deeper", "inside", "whole"]))
        // Case does not tell two folders apart on the iPhone's data volume.
        #expect(rule(root: "/VS310/obsidian", folders: [(id: "a", path: "\(root)/A")]) == .known(["a"]))
        // Alone in the selected folder, or with only vaults whose directory
        // is not there: another folder cuts nothing off.
        #expect(rule(root: root, folders: [(id: "own", path: "\(root)/Work")], excluding: "own").allowAnotherFolder)
        #expect(rule(
            root: root,
            folders: [(id: "own", path: "\(root)/Work"), (id: "gone", path: "\(root)/Gone")],
            excluding: "own",
            look: goneIsNotThere
        ).allowAnotherFolder)
    }

    @Test("A look that cannot tell counts, and only folders in the selected folder are looked at")
    func aLookThatCannotTellCounts() {
        var looked: [String] = []
        let answer = rule(
            root: root,
            folders: [(id: "unread", path: "\(root)/Unread"), (id: "elsewhere", path: "/vs310/Other/Vault")],
            look: { looked.append($0); return .cannotTell }
        )
        #expect(answer == .known(["unread"]))
        #expect(looked == ["\(root)/Unread"])
    }

    @Test("The look at the disk: a directory is there; a missing path, a file, a path under a file are not; an unreadable parent cannot tell")
    func theLiveLook() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("vs310-look-\(UUID().uuidString)", isDirectory: true)
        let vault = base.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("note.md")
        try Data("x".utf8).write(to: file)

        #expect(SyncthingManager.lookAtDirectory(vault.path) == .there)
        #expect(SyncthingManager.lookAtDirectory(base.appendingPathComponent("Gone").path) == .notThere)
        #expect(SyncthingManager.lookAtDirectory(file.path) == .notThere)
        #expect(SyncthingManager.lookAtDirectory(file.appendingPathComponent("Vault").path) == .notThere)

        // A folder that cannot be searched: what lies in it cannot be told,
        // so a vault there counts.
        let locked = base.appendingPathComponent("Locked", isDirectory: true)
        try FileManager.default.createDirectory(
            at: locked.appendingPathComponent("Vault", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(SyncthingManager.lookAtDirectory(locked.appendingPathComponent("Vault").path) == .cannotTell)
    }
}

/// The notice about the selected folder: its text, its folder picker and
/// its keep button follow the one rule, not its own count of vaults.
@Suite("The notice's text and buttons follow the rule (#310)")
struct Issue310NoticeTests {
    private func notice(
        _ vaults: SyncthingManager.SelectedFolderVaults,
        folderIDs: [String] = ["a"]
    ) throws -> SyncthingManager.SyncIssueItem {
        try #require(SyncthingManager.obsidianVisibilityIssues(
            findings: [.init(kind: .selectedFolderNotAnAppFolder, folderIDs: folderIDs, tokens: ["t"])],
            labels: ["a": "Alpha"],
            selectedFolderVaults: vaults
        ).first)
    }

    private static let waiting = "VaultSync cannot tell yet which vaults are set up in this folder. Once it can, this notice says what to do."

    @Test("No vault there whose directory is there: the picker, its step in the text, and nothing to keep")
    func anotherFolderMayBeSelected() throws {
        let allowed = try notice(.known([]))
        #expect(SyncthingManager.noticeOffersFolderPicker(allowed, selectedFolderVaults: .known([])))
        #expect(!SyncthingManager.noticeOffersKeeping(allowed, selectedFolderVaults: .known([])))
        #expect(allowed.remediation.hasPrefix("Tap Select Obsidian's Folder."))
        #expect(!allowed.remediation.contains("remove the vaults here"))
        #expect(!allowed.message.contains("Alpha"))
    }

    @Test("A vault set up there: no picker, the text says to remove the vaults first, and keeping is offered")
    func vaultsAreSetUpThere() throws {
        let held = try notice(.known(["a"]))
        #expect(!SyncthingManager.noticeOffersFolderPicker(held, selectedFolderVaults: .known(["a"])))
        #expect(SyncthingManager.noticeOffersKeeping(held, selectedFolderVaults: .known(["a"])))
        #expect(held.remediation.contains("remove the vaults here"))
        #expect(held.message.contains("Alpha"))
    }

    @Test("No answer yet, as during a reconcile: no picker, and the text names neither the picker nor a removal — it waits")
    func noAnswerYet() throws {
        // A notice found while the folder held vaults, and one found while
        // it held none: neither step can be told while the answer is not in.
        for folderIDs in [["a"], []] {
            let waiting = try notice(.unknown, folderIDs: folderIDs)
            #expect(!SyncthingManager.noticeOffersFolderPicker(waiting, selectedFolderVaults: .unknown))
            #expect(waiting.remediation == Self.waiting)
            #expect(!waiting.remediation.contains("Select Obsidian's Folder"))
            #expect(!waiting.remediation.contains("remove"))
            #expect(SyncthingManager.noticeOffersKeeping(waiting, selectedFolderVaults: .unknown) == !folderIDs.isEmpty)
        }
    }

    @Test("Without the rule's answer, the finding's own vaults stand for it")
    func withoutTheAnswer() throws {
        let withVaults = try #require(SyncthingManager.obsidianVisibilityIssues(
            findings: [.init(kind: .selectedFolderNotAnAppFolder, folderIDs: ["a"], tokens: ["t"])],
            labels: ["a": "Alpha"]
        ).first)
        #expect(withVaults.remediation.contains("remove the vaults here"))
        let empty = try #require(SyncthingManager.obsidianVisibilityIssues(
            findings: [.init(kind: .selectedFolderNotAnAppFolder, folderIDs: [], tokens: ["t"])],
            labels: [:]
        ).first)
        #expect(empty.remediation.hasPrefix("Tap Select Obsidian's Folder."))
    }
}

/// A folder status as the bridge reports it.
fileprivate func folderStatus(_ state: String, reason: String? = nil) -> SyncthingManager.FolderStatusInfo {
    SyncthingManager.FolderStatusInfo(payload: .init(
        state: state,
        stateChanged: "2026-11-27T09:00:00Z",
        completionPct: 100,
        globalBytes: 0,
        globalFiles: 0,
        localBytes: 0,
        localFiles: 0,
        needBytes: 0,
        needFiles: 0,
        inProgressBytes: 0,
        errorReason: reason,
        errorMessage: nil,
        errorPath: nil,
        errorChanged: nil
    ))
}

@MainActor
@Suite("The vault card offers Reconnect to Obsidian only by the rule (#310)")
struct Issue310VaultCardTests {
    private let root = "/vs310-card/Obsidian"

    private func folder(_ id: String, paused: Bool = false) -> SyncthingManager.FolderInfo {
        SyncthingManager.FolderInfo(
            id: id, label: id, path: "\(root)/\(id)", type: "sendreceive", paused: paused, deviceIDs: []
        )
    }

    private func status(_ state: String, reason: String? = nil) -> SyncthingManager.FolderStatusInfo {
        folderStatus(state, reason: reason)
    }

    /// The look at the disk the rule takes: the directories of `notThere`
    /// are not there, `cannotTell`'s cannot be told, every other one is.
    private func look(
        notThere: Set<String>,
        cannotTell: Set<String> = []
    ) -> (String) -> SyncthingManager.DirectoryLook {
        let root = self.root
        return { path in
            let id = String(path.dropFirst(root.count + 1))
            if notThere.contains(id) { return .notThere }
            return cannotTell.contains(id) ? .cannotTell : .there
        }
    }

    /// A running engine whose last path reconcile was given `root` and has
    /// completed, with `gone` in folder_path_missing and its directory not
    /// there, and every other folder idle with its directory there. IDs
    /// carry a UUID: nothing here is shared with another suite.
    private func manager(
        gone: String,
        others: [SyncthingManager.FolderInfo] = [],
        settle: Bool = true,
        root: String?? = nil
    ) -> SyncthingManager {
        let manager = SyncthingManager()
        manager._testSetRunning(true)
        manager._testSetFolders([folder(gone)] + others)
        var statuses = [gone: status("error", reason: "folder_path_missing")]
        for other in others { statuses[other.id] = status("idle") }
        manager._testSetFolderStatuses(statuses)
        manager.directoryLook = look(notThere: [gone])
        manager._testSetLastReconcileObsidianRoot(root ?? self.root)
        if settle {
            manager._testFinishReconcile(manager._testBeginReconcile(), finding: FolderPathReconciler.Outcome())
        }
        return manager
    }

    private func card(_ manager: SyncthingManager, _ id: String, rel: [String: String]) throws -> SyncthingManager.UnreachableFolder {
        try #require(manager.unreachableFolders(rel: rel).first { $0.id == id })
    }

    @Test("Case 1: the vault is alone in the selected folder — Reconnect, and the text for storage that is gone")
    func aloneInTheSelectedFolder() throws {
        let gone = "work-\(UUID().uuidString)"
        let card = try self.card(self.manager(gone: gone), gone, rel: [gone: "Work"])
        #expect(card.offersReconnect)
        #expect(card.explanation == "This vault points to storage that no longer exists on this iPhone, so it can no longer sync.")
    }

    @Test("Case 2: another vault still syncs there — no Reconnect, and the text says why and names the ways on")
    func anotherVaultSyncsThere() throws {
        let gone = "work-\(UUID().uuidString)"
        let notes = folder("notes-\(UUID().uuidString)")
        let card = try self.card(self.manager(gone: gone, others: [notes]), gone, rel: [gone: "Work", notes.id: "Notes"])
        #expect(!card.offersReconnect)
        #expect(card.explanation == SyncthingManager.UnreachableFolder.goneExplanationWhileOtherVaultsAreSetUp)
        #expect(card.explanation.contains("Other vaults are still set up in the folder you selected"))
        #expect(card.explanation.contains("move it back to its place, shown under Location"))
        #expect(card.explanation.contains("Otherwise remove this vault and accept the vault again under Pending Shares once it shows there"))
    }

    @Test("A paused vault in the selected folder counts: another selection cuts it off too")
    func pausedVaultCounts() throws {
        let gone = "work-\(UUID().uuidString)"
        let paused = folder("paused-\(UUID().uuidString)", paused: true)
        let card = try self.card(self.manager(gone: gone, others: [paused]), gone, rel: [gone: "Work", paused.id: "Paused"])
        #expect(!card.offersReconnect)
    }

    @Test("Two vaults whose directories a look finds not there: each one's card offers Reconnect, whatever its error says")
    func twoGoneVaults() throws {
        let first = "first-\(UUID().uuidString)"
        let second = "second-\(UUID().uuidString)"
        let manager = SyncthingManager()
        manager._testSetRunning(true)
        manager._testSetFolders([folder(first), folder(second)])
        manager._testSetFolderStatuses([
            first: status("error", reason: "folder_path_missing"),
            second: status("error", reason: "permission_denied"),
        ])
        manager.directoryLook = look(notThere: [first, second])
        manager._testSetLastReconcileObsidianRoot(root)
        manager._testFinishReconcile(manager._testBeginReconcile(), finding: FolderPathReconciler.Outcome())
        let rel = [first: "First", second: "Second"]
        #expect(try self.card(manager, first, rel: rel).offersReconnect)
        #expect(try self.card(manager, second, rel: rel).offersReconnect)
    }

    @Test("A vault whose status is fine but whose directory a look finds not there does not count")
    func aFineStatusDoesNotDecide() throws {
        let gone = "work-\(UUID().uuidString)"
        let notes = folder("notes-\(UUID().uuidString)")
        let manager = self.manager(gone: gone, others: [notes])
        // The engine has not looked at Notes again since its folder went.
        manager.directoryLook = look(notThere: [gone, notes.id])
        #expect(manager.selectedFolderVaults == .known([]))
        let card = try self.card(manager, gone, rel: [gone: "Work", notes.id: "Notes"])
        #expect(card.offersReconnect)
    }

    @Test("A look that fails counts: no Reconnect while another vault's directory cannot be told")
    func aLookThatFailsCounts() throws {
        let gone = "work-\(UUID().uuidString)"
        let notes = folder("notes-\(UUID().uuidString)")
        let manager = self.manager(gone: gone, others: [notes])
        manager.directoryLook = look(notThere: [gone], cannotTell: [notes.id])
        #expect(manager.selectedFolderVaults == .known([notes.id]))
        #expect(try !self.card(manager, gone, rel: [gone: "Work", notes.id: "Notes"]).offersReconnect)
    }

    @Test("A vault in an error without a card of its own counts: the engine refusing its directory (#329) withholds Reconnect")
    func aVaultRefusedForItsDirectoryCounts() throws {
        let gone = "work-\(UUID().uuidString)"
        let refused = "notes-\(UUID().uuidString)"
        let manager = SyncthingManager()
        manager._testSetRunning(true)
        manager._testSetFolders([folder(gone), folder(refused)])
        manager._testSetFolderStatuses([
            gone: status("error", reason: "folder_path_missing"),
            refused: status("error", reason: "folder_not_its_directory"),
        ])
        manager.directoryLook = look(notThere: [gone])
        manager._testSetLastReconcileObsidianRoot(root)
        manager._testFinishReconcile(manager._testBeginReconcile(), finding: FolderPathReconciler.Outcome())
        // Stopped in its place, with a directory there: it counts as a vault
        // set up there, and the card does not say that it syncs.
        #expect(manager.selectedFolderVaults == .known([refused]))
        let card = try self.card(manager, gone, rel: [gone: "Work", refused: "Notes"])
        #expect(!card.offersReconnect)
        #expect(card.explanation.contains("Other vaults are still set up in the folder you selected"))
        #expect(!card.explanation.contains("still sync"))
    }

    @Test("Case 4: a copy found while another vault syncs there — no Reconnect, the copy's text without another selection")
    func copyWhileAnotherVaultSyncs() throws {
        let gone = "work-\(UUID().uuidString)"
        let notes = folder("notes-\(UUID().uuidString)")
        let manager = self.manager(gone: gone, others: [notes])
        manager._testSetFoldersWithoutTheirStorage([gone])
        let card = try self.card(manager, gone, rel: [gone: "Work", notes.id: "Notes"])
        #expect(!card.offersReconnect)
        #expect(card.explanation == SyncthingManager.UnreachableFolder.copyExplanationWithoutAnotherFolder(
            syncsSelectedFolderItself: false,
            otherVaultsSetUpThere: true
        ))
        #expect(!card.explanation.contains("select the folder that contains it"))
        #expect(card.explanation.contains("do not combine them"))
        #expect(card.troubleshootingURL?.fragment == "the-folder-found-is-a-copy")

        // Alone, the copy's card keeps its text and its Reconnect.
        let alone = self.manager(gone: gone)
        alone._testSetFoldersWithoutTheirStorage([gone])
        let aloneCard = try self.card(alone, gone, rel: [gone: "Work"])
        #expect(aloneCard.offersReconnect)
        #expect(aloneCard.explanation == SyncthingManager.UnreachableFolder.copyExplanation(syncsSelectedFolderItself: false))
    }

    @Test("A copy's card names no selection it does not offer: while it cannot be told, and for a vault that syncs the selected folder itself")
    func aCopyCardNamesNoSelectionItDoesNotOffer() throws {
        func expectNoSelection(_ card: SyncthingManager.UnreachableFolder) {
            #expect(!card.offersReconnect)
            #expect(!card.explanation.contains("select the folder"))
            #expect(!card.explanation.contains("select that folder"))
        }
        let gone = "work-\(UUID().uuidString)"
        let notes = folder("notes-\(UUID().uuidString)")

        // During a reconcile in flight it cannot be told.
        let inFlight = self.manager(gone: gone, settle: false)
        inFlight._testSetFoldersWithoutTheirStorage([gone])
        let unknown = try self.card(inFlight, gone, rel: [gone: "Work"])
        expectNoSelection(unknown)
        #expect(unknown.explanation == SyncthingManager.UnreachableFolder.copyExplanationWithoutAnotherFolder(
            syncsSelectedFolderItself: false,
            otherVaultsSetUpThere: false
        ))
        #expect(unknown.explanation.contains("cannot tell yet"))
        #expect(unknown.explanation.contains("do not combine them"))

        // A vault from before 3.0 that syncs the selected folder itself,
        // with other vaults set up there (legacy vaults inside it).
        let itself = self.manager(gone: gone, others: [notes])
        itself._testSetFoldersWithoutTheirStorage([gone])
        let withOthers = try self.card(itself, gone, rel: [gone: "", notes.id: "Notes"])
        expectNoSelection(withOthers)
        #expect(withOthers.explanation == SyncthingManager.UnreachableFolder.copyExplanationWithoutAnotherFolder(
            syncsSelectedFolderItself: true,
            otherVaultsSetUpThere: true
        ))

        // The same while it cannot be told.
        let itselfInFlight = self.manager(gone: gone, settle: false)
        itselfInFlight._testSetFoldersWithoutTheirStorage([gone])
        let itselfUnknown = try self.card(itselfInFlight, gone, rel: [gone: ""])
        expectNoSelection(itselfUnknown)
        #expect(itselfUnknown.explanation == SyncthingManager.UnreachableFolder.copyExplanationWithoutAnotherFolder(
            syncsSelectedFolderItself: true,
            otherVaultsSetUpThere: false
        ))

        // Once Reconnect is offered, the card names the selection again.
        let alone = self.manager(gone: gone)
        alone._testSetFoldersWithoutTheirStorage([gone])
        let offered = try self.card(alone, gone, rel: [gone: ""])
        #expect(offered.offersReconnect)
        #expect(offered.explanation == SyncthingManager.UnreachableFolder.copyExplanation(syncsSelectedFolderItself: true))
    }

    @Test("Cases 5 and 7 are unchanged: no Reconnect for an overlap, nor for a vault without a place under the selected folder")
    func unchangedCases() throws {
        let gone = "work-\(UUID().uuidString)"
        let manager = self.manager(gone: gone)
        #expect(try !self.card(manager, gone, rel: [:]).offersReconnect)
        manager._testSetFoldersOverlappingAnotherFolder([gone])
        #expect(try !self.card(manager, gone, rel: [gone: "Work"]).offersReconnect)
    }

    @Test("At launch the button waits for the first settled read and then shows, without a relaunch")
    func ordinaryLaunch() throws {
        let gone = "work-\(UUID().uuidString)"
        let manager = self.manager(gone: gone, settle: false)
        let before = try self.card(manager, gone, rel: [gone: "Work"])
        #expect(!before.offersReconnect)
        // What it cannot tell yet, the card does not claim.
        #expect(before.explanation == "This vault points to storage that no longer exists on this iPhone, so it can no longer sync.")

        manager._testFinishReconcile(manager._testBeginReconcile(), finding: FolderPathReconciler.Outcome())
        #expect(try self.card(manager, gone, rel: [gone: "Work"]).offersReconnect)
    }

    @Test("Without a running engine it cannot be told: no Reconnect on the card")
    func engineNotRunning() throws {
        let gone = "work-\(UUID().uuidString)"
        let manager = self.manager(gone: gone)
        manager._testSetRunning(false)
        #expect(manager.selectedFolderVaults == .unknown)
        #expect(try !self.card(manager, gone, rel: [gone: "Work"]).offersReconnect)
    }

    @Test("Access to the selected folder lost: nothing is cut off, so the card offers Reconnect")
    func accessLost() throws {
        // The reconcile is given no selected folder once access is lost.
        let gone = "work-\(UUID().uuidString)"
        let notes = folder("notes-\(UUID().uuidString)")
        let manager = self.manager(gone: gone, others: [notes], root: .some(nil))
        #expect(manager.selectedFolderVaults == .known([]))
        #expect(try self.card(manager, gone, rel: [gone: "Work", notes.id: "Notes"]).offersReconnect)
    }

    @Test("Access lost during a session: the cards judge by the folder the pick will ask with — none — and the access card rules")
    func accessLostMidSession() throws {
        // The last reconcile was given the selected folder; access was lost
        // after it, and nothing has reconciled since.
        let gone = "work-\(UUID().uuidString)"
        let notes = folder("notes-\(UUID().uuidString)")
        let manager = self.manager(gone: gone, others: [notes])
        let rel = [gone: "Work", notes.id: "Notes"]

        let readable = try #require(manager.unreachableFolders(rel: rel, selectedFolderReadable: true).first)
        #expect(!readable.offersReconnect)

        let lost = try #require(manager.unreachableFolders(rel: rel, selectedFolderReadable: false).first)
        #expect(lost.offersReconnect)
        #expect(lost.explanation == "This vault points to storage that no longer exists on this iPhone, so it can no longer sync.")
        #expect(!lost.explanation.contains("does not offer another folder"))
    }

    @Test("The rule is asked once for all cards, not once per card")
    func theRuleIsAskedOncePerPass() throws {
        let first = "first-\(UUID().uuidString)"
        let second = "second-\(UUID().uuidString)"
        let notes = folder("notes-\(UUID().uuidString)")
        let manager = SyncthingManager()
        manager._testSetRunning(true)
        manager._testSetFolders([folder(first), folder(second), notes])
        manager._testSetFolderStatuses([
            first: status("error", reason: "folder_path_missing"),
            second: status("error", reason: "folder_path_missing"),
            notes.id: status("idle"),
        ])
        let looks = look(notThere: [first, second])
        var looked = 0
        manager.directoryLook = { looked += 1; return looks($0) }
        manager._testSetLastReconcileObsidianRoot(root)
        manager._testFinishReconcile(manager._testBeginReconcile(), finding: FolderPathReconciler.Outcome())
        looked = 0

        let cards = manager.unreachableFolders(rel: [first: "First", second: "Second", notes.id: "Notes"])
        #expect(cards.count == 2)
        #expect(looked == 3)
        // Each card leaves its own vault out, and Notes counts for both.
        #expect(cards.allSatisfy { $0.selectedFolderVaults == .known([notes.id]) })
    }
}

@MainActor
@Suite("Every folder picker ends in a grant that holds the rule (#310)")
struct Issue310GrantTests {
    private func makeFolder(_ name: String) throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("vs310-\(UUID().uuidString)", isDirectory: true)
        let folder = base.appendingPathComponent(name, isDirectory: true)
        let vault = folder.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(
            at: vault.appendingPathComponent(".obsidian", isDirectory: true),
            withIntermediateDirectories: true
        )
        return folder
    }

    /// The live environment with the parts a test cannot have replaced: the
    /// security scope and the bookmark store. An install that syncs: the
    /// rule of existing installs applies to the folder's validation.
    private func environment(
        _ vaults: @escaping @MainActor (String?) -> SyncthingManager.SelectedFolderVaults
    ) -> VaultManager.Environment {
        var environment = VaultManager.Environment.live
        let access = BookmarkService.AccessEnvironment(start: { _ in true }, stop: { _ in })
        environment.acquireAccess = { url, owner in
            BookmarkService.acquireAccess(to: url, owner: owner, environment: access)
        }
        environment.makeBookmarkData = { _ in Data("issue-310".utf8) }
        environment.persistBookmarkData = { _ in }
        environment.refreshBookmarkData = { _, _ in true }
        environment.resolveBookmark = { nil }
        environment.hasBookmark = { false }
        environment.cleanupLegacyBookmarks = {}
        environment.hasSyncedFolders = { true }
        environment.selectedFolderVaults = vaults
        return environment
    }

    private static let othersRefusal = "Vaults are still set up in the folder VaultSync is connected to, and selecting another folder would cut them off from it. VaultSync keeps the current folder. You can select the same folder again; to use another one, remove the vaults that are set up in the current folder first."
    private static let unknownRefusal = "VaultSync cannot tell yet which vaults are set up in the folder it is connected to, so it keeps that folder for now. You can select the same folder again; to select another one, try again in a moment."

    @Test("While other vaults sync in the selected folder, another folder is refused and the selected one is taken again")
    func otherVaultsSync() throws {
        let selected = try makeFolder("Obsidian")
        let other = try makeFolder("Elsewhere")
        var asked: [String?] = []
        let manager = VaultManager(environment: environment { asked.append($0); return .known(["notes"]) })
        manager._testSetAccess(accessible: true, detectedVaults: ["Vault"], obsidianDirectoryURL: selected)

        #expect(manager.grantAccess(url: other) == Self.othersRefusal)
        #expect(manager.obsidianDirectoryURL == selected)
        #expect(asked == [selected.path])

        // The same folder again renews the grant and cuts nothing off — also
        // spelled with the `/private` the picker may hand out.
        #expect(manager.grantAccess(url: selected) == nil)
        let spelledOtherwise = URL(fileURLWithPath: FolderPathReconciler.canonical(selected.path), isDirectory: true)
        #expect(manager.grantAccess(url: spelledOtherwise) == nil)
    }

    @Test("While it cannot be told, another folder is refused and the selected one is taken again")
    func cannotBeTold() throws {
        let selected = try makeFolder("Obsidian")
        let other = try makeFolder("Elsewhere")
        let manager = VaultManager(environment: environment { _ in .unknown })
        manager._testSetAccess(accessible: true, detectedVaults: ["Vault"], obsidianDirectoryURL: selected)

        #expect(manager.grantAccess(url: other) == Self.unknownRefusal)
        #expect(manager.grantAccess(url: selected) == nil)
    }

    @Test("Without an engine (the environment without a manager that runs it), another folder is refused while one is selected")
    func engineNotRunning() throws {
        let selected = try makeFolder("Obsidian")
        let other = try makeFolder("Elsewhere")
        var environment = environment { _ in .known([]) }
        environment.selectedFolderVaults = VaultManager.Environment.live.selectedFolderVaults
        let manager = VaultManager(environment: environment)
        manager._testSetAccess(accessible: true, detectedVaults: ["Vault"], obsidianDirectoryURL: selected)

        #expect(manager.grantAccess(url: other) == Self.unknownRefusal)
        #expect(manager.grantAccess(url: selected) == nil)
    }

    @Test("Nothing else syncs there: another folder is taken")
    func nothingElseSyncs() throws {
        let selected = try makeFolder("Obsidian")
        let other = try makeFolder("Elsewhere")
        let manager = VaultManager(environment: environment { _ in .known([]) })
        manager._testSetAccess(accessible: true, detectedVaults: ["Vault"], obsidianDirectoryURL: selected)

        #expect(manager.grantAccess(url: other) == nil)
        #expect(manager.obsidianDirectoryURL == other)
    }

    @Test("Access lost: the access card's Reconnect takes the same folder and another one")
    func accessLost() throws {
        let selected = try makeFolder("Obsidian")
        let other = try makeFolder("Elsewhere")
        // The rule is asked with no selected folder, as the app's is when
        // access is lost, and answers as the engine's manager does then.
        var asked: [String?] = []
        let vaults: @MainActor (String?) -> SyncthingManager.SelectedFolderVaults = { root in
            asked.append(root)
            return root == nil ? .known([]) : .known(["notes"])
        }
        let manager = VaultManager(environment: environment(vaults))
        manager._testSetAccess(accessible: false, detectedVaults: [], obsidianDirectoryURL: selected)
        #expect(manager.grantAccess(url: other) == nil)
        #expect(asked == [nil])

        let again = VaultManager(environment: environment(vaults))
        again._testSetAccess(accessible: false, detectedVaults: [], obsidianDirectoryURL: nil)
        #expect(again.grantAccess(url: selected) == nil)
    }

    /// The review's case: vaults whose folder cannot be read report
    /// permission_denied, also for a while after access is back, until the
    /// engine looks at them again. Their directories are there, so they
    /// count — on their cards, on the notice and at the pick — with the
    /// real look at the disk.
    @Test("Vaults that report permission_denied while their directories are there count on the cards, on the notice and at the pick")
    func vaultsThatCannotBeReadCountEverywhere() throws {
        let selected = try makeFolder("Obsidian")
        let other = try makeFolder("Elsewhere")
        let first = "a-\(UUID().uuidString)"
        let second = "b-\(UUID().uuidString)"
        for name in ["A", "B"] {
            try FileManager.default.createDirectory(
                at: selected.appendingPathComponent(name, isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        let syncthing = SyncthingManager()
        syncthing._testSetRunning(true)
        syncthing._testSetFolders([
            SyncthingManager.FolderInfo(id: first, label: "A", path: selected.appendingPathComponent("A").path, type: "sendreceive", paused: false, deviceIDs: []),
            SyncthingManager.FolderInfo(id: second, label: "B", path: selected.appendingPathComponent("B").path, type: "sendreceive", paused: false, deviceIDs: []),
        ])
        syncthing._testSetFolderStatuses([
            first: folderStatus("error", reason: "permission_denied"),
            second: folderStatus("error", reason: "permission_denied"),
        ])
        syncthing._testSetLastReconcileObsidianRoot(selected.path)
        syncthing._testFinishReconcile(syncthing._testBeginReconcile(), finding: FolderPathReconciler.Outcome())
        let rel = [first: "A", second: "B"]

        #expect(syncthing.selectedFolderVaults == .known([first, second].sorted()))

        // The cards: each one counts the other.
        let cards = syncthing.unreachableFolders(rel: rel)
        #expect(cards.count == 2)
        #expect(cards.allSatisfy { !$0.offersReconnect })

        // The notice: no picker, its text says to remove the vaults first,
        // and it can be kept.
        let notice = try #require(SyncthingManager.obsidianVisibilityIssues(
            findings: [.init(kind: .selectedFolderNotAnAppFolder, folderIDs: [first, second], tokens: ["t"])],
            labels: [first: "A", second: "B"],
            selectedFolderVaults: syncthing.selectedFolderVaults
        ).first)
        #expect(!SyncthingManager.noticeOffersFolderPicker(notice, selectedFolderVaults: syncthing.selectedFolderVaults))
        #expect(SyncthingManager.noticeOffersKeeping(notice, selectedFolderVaults: syncthing.selectedFolderVaults))
        #expect(notice.remediation.contains("remove the vaults here"))

        // The pick: another folder is refused, the same one taken again.
        let manager = VaultManager(environment: environment { syncthing.vaultsSyncingInSelectedFolder(selectedRoot: $0) })
        manager._testSetAccess(accessible: true, detectedVaults: ["A", "B"], obsidianDirectoryURL: selected)
        #expect(manager.grantAccess(url: other) == Self.othersRefusal)
        #expect(manager.obsidianDirectoryURL == selected)
        #expect(manager.grantAccess(url: selected) == nil)

        // Access really lost: the pick asks with no selected folder and is
        // not locked out — the access card's picker takes another folder.
        manager._testSetAccess(accessible: false, detectedVaults: [], obsidianDirectoryURL: selected)
        #expect(manager.grantAccess(url: other) == nil)
    }

    @Test("First setup: nothing is selected, the picked folder is taken")
    func firstSetup() throws {
        let picked = try makeFolder("Obsidian")
        let manager = VaultManager(environment: environment(VaultManager.Environment.live.selectedFolderVaults))
        #expect(manager.grantAccess(url: picked) == nil)
    }

    /// The sources hold the rule's wiring: every folder picker hands its
    /// folder to `grantAccess` through the reconnect flow, the app builds its
    /// `VaultManager` with the manager that runs the engine, the grant asks
    /// before it writes the one bookmark, and nothing outside `VaultManager`
    /// can set the selected folder.
    @Test("Every folder picker ends in the grant, and the grant asks before it writes")
    func everyPickerEndsInTheGrant() throws {
        let sources = URL(fileURLWithPath: "\(#filePath)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("VaultSync", isDirectory: true)
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        #expect(files.count > 20)

        func codeLines(_ text: String) -> [String] {
            text.components(separatedBy: "\n").filter {
                let line = $0.trimmingCharacters(in: .whitespaces)
                return !line.hasPrefix("//") && !line.hasPrefix("*")
            }
        }

        var pickers = 0
        for file in files {
            let lines = codeLines(try String(contentsOf: file, encoding: .utf8))
            let opened = lines.filter {
                $0.range(of: #"(^|[^A-Za-z0-9_])FolderPicker\("#, options: .regularExpression) != nil
            }.count
            guard opened > 0 else { continue }
            pickers += opened
            let flows = lines.filter { $0.contains("ObsidianReconnectFlow.run(") }.count
            let grants = lines.filter { $0.contains("vaultManager.grantAccess(url:") }.count
            #expect(flows == opened, "\(file.lastPathComponent): \(opened) picker(s), \(flows) reconnect flow(s)")
            #expect(grants == opened, "\(file.lastPathComponent): \(opened) picker(s), \(grants) grant(s)")
        }
        #expect(pickers >= 2)

        let app = try String(contentsOf: sources.appendingPathComponent("App/VaultSyncApp.swift"), encoding: .utf8)
        #expect(app.contains("VaultManager(environment: .live(syncthingManager: syncthing))"))

        let vaultManager = codeLines(try String(
            contentsOf: sources.appendingPathComponent("Services/VaultManager.swift"),
            encoding: .utf8
        )).joined(separator: "\n")
        #expect(vaultManager.contains("private(set) var obsidianDirectoryURL"))
        #expect(vaultManager.components(separatedBy: "environment.persistBookmarkData(").count == 2)
        let grant = try #require(vaultManager.range(of: "func grantAccess(url: URL"))
        let asks = try #require(vaultManager.range(of: "anotherFolderRefusal(for: url)"))
        let writes = try #require(vaultManager.range(of: "environment.persistBookmarkData("))
        #expect(grant.lowerBound < asks.lowerBound)
        #expect(asks.lowerBound < writes.lowerBound)
    }
}
