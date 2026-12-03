import Foundation
import Testing
@testable import VaultSync

/// The folder picker is offered, and a folder other than the selected one is
/// taken, only while no other vault syncs in the selected folder (#310,
/// decision 060). A new selection replaces the one grant those vaults are
/// read through and cuts them off from the folder they live in; the vault
/// card's "Reconnect to Obsidian" opened the picker without that rule.
@Suite("The folder picker only while no other vault syncs in the selected folder (#310)")
struct Issue310SelectedFolderVaultsRuleTests {
    private let root = "/vs310/Obsidian"

    private func rule(
        root: String?,
        engineRunning: Bool = true,
        pathsSettled: Bool = true,
        folderListPending: Bool = false,
        folders: [(id: String, path: String)],
        unreachable: Set<String> = [],
        excluding: String? = nil
    ) -> SyncthingManager.SelectedFolderVaults {
        SyncthingManager.vaultsSyncing(
            inSelectedFolder: root,
            engineRunning: engineRunning,
            pathsSettled: pathsSettled,
            folderListPending: folderListPending,
            folders: folders,
            unreachable: unreachable,
            excluding: excluding,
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

    @Test("Every other vault in the selected folder counts; one with its own card for an unreachable folder does not")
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
        #expect(rule(root: root, folders: folders, unreachable: ["gone"], excluding: "own")
            == .known(["deeper", "inside", "whole"]))
        // Case does not tell two folders apart on the iPhone's data volume.
        #expect(rule(root: "/VS310/obsidian", folders: [(id: "a", path: "\(root)/A")]) == .known(["a"]))
        // Alone in the selected folder, or with only vaults that cannot be
        // reached: another folder cuts nothing off.
        #expect(rule(root: root, folders: [(id: "own", path: "\(root)/Work")], excluding: "own").allowAnotherFolder)
        #expect(rule(
            root: root,
            folders: [(id: "own", path: "\(root)/Work"), (id: "gone", path: "\(root)/Gone")],
            unreachable: ["gone"],
            excluding: "own"
        ).allowAnotherFolder)
    }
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

    /// A running engine whose last path reconcile was given `root` and has
    /// completed, with `gone` in folder_path_missing and every other folder
    /// idle. IDs carry a UUID: nothing here is shared with another suite.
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
        #expect(card.explanation == SyncthingManager.UnreachableFolder.goneExplanationWhileOtherVaultsSync)
        #expect(card.explanation.contains("Other vaults still sync in the folder you selected"))
        #expect(card.explanation.contains("move it back to its place, shown under Location"))
        #expect(card.explanation.contains("wait ten seconds, close VaultSync in the app switcher"))
    }

    @Test("A paused vault in the selected folder counts: another selection cuts it off too")
    func pausedVaultCounts() throws {
        let gone = "work-\(UUID().uuidString)"
        let paused = folder("paused-\(UUID().uuidString)", paused: true)
        let card = try self.card(self.manager(gone: gone, others: [paused]), gone, rel: [gone: "Work", paused.id: "Paused"])
        #expect(!card.offersReconnect)
    }

    @Test("Two vaults whose folders are both gone: each one's card offers Reconnect")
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
        manager._testSetLastReconcileObsidianRoot(root)
        manager._testFinishReconcile(manager._testBeginReconcile(), finding: FolderPathReconciler.Outcome())
        let rel = [first: "First", second: "Second"]
        #expect(try self.card(manager, first, rel: rel).offersReconnect)
        #expect(try self.card(manager, second, rel: rel).offersReconnect)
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
        manager._testSetLastReconcileObsidianRoot(root)
        manager._testFinishReconcile(manager._testBeginReconcile(), finding: FolderPathReconciler.Outcome())
        // Not one of the errors that give a vault its own card: it counts as
        // a vault that syncs there, and the rule fails closed.
        #expect(manager.selectedFolderVaults == .known([refused]))
        #expect(try !self.card(manager, gone, rel: [gone: "Work", refused: "Notes"]).offersReconnect)
    }

    @Test("Case 4: a copy found while another vault syncs there — no Reconnect, the copy's text without another selection")
    func copyWhileAnotherVaultSyncs() throws {
        let gone = "work-\(UUID().uuidString)"
        let notes = folder("notes-\(UUID().uuidString)")
        let manager = self.manager(gone: gone, others: [notes])
        manager._testSetFoldersWithoutTheirStorage([gone])
        let card = try self.card(manager, gone, rel: [gone: "Work", notes.id: "Notes"])
        #expect(!card.offersReconnect)
        #expect(card.explanation == SyncthingManager.UnreachableFolder.copyExplanationWhileOtherVaultsSync)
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

    private static let othersRefusal = "Other vaults still sync in the folder VaultSync is connected to, and selecting another folder would cut them off from it. VaultSync keeps the current folder. You can select the same folder again; to use another one, remove the vaults that sync in the current folder first."
    private static let unknownRefusal = "VaultSync cannot tell yet which vaults sync in the folder it is connected to, so it keeps that folder for now. You can select the same folder again; to select another one, try again once VaultSync has finished starting."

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
