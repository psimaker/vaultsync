import Foundation
import Testing
@testable import VaultSync

/// A vault whose own place holds another folder than the one it synced in —
/// which may be a copy put there by hand — is refused by the engine before
/// every scan, pull and write of its filters (#329, decision 084). The
/// bridge gives such a folder the reason `folder_not_its_directory`, and a
/// folder whose check could not be made, because a read failed, the reason
/// `folder_directory_unchecked`. Until the app knew both, the vault showed
/// "Folder Sync Error" with the engine's English text, and a failed rescan
/// or filter write "VaultSync reported an unexpected error."
@Suite("A vault with a copy in its own place says so, and a check that could not be made says that (#329)")
struct Issue329CopyInItsOwnPlaceTests {

    static let titleKey = "A Different Folder Is in the Vault's Place"
    static let copyKey = "The folder now in this vault's place is not the folder this vault synced in. It may be a copy put there. While this stands, VaultSync syncs nothing into it or out of it, and your notes there stay as they are. If the vault's own folder still exists, move the folder now in its place somewhere else, then put the vault's own folder back under its name. Otherwise, or if this message is still shown afterwards, remove this vault on this iPhone, wait ten seconds, close VaultSync in the app switcher and open it again, and accept the vault again under Pending Shares once it shows there. If the share then says that its folder already holds files, do not combine them: tap \"Choose Vault…\" and give the vault another folder name. Keep the folder that was in the vault's place until you have copied over the notes only it holds."
    static let uncheckedTitleKey = "Folder Could Not Be Checked"
    static let uncheckedKey = "VaultSync could not check that this vault's folder is the folder it synced in, so it does not sync the vault for now. Until the check works, nothing in the folder is changed or sent to your other devices."
    static let uncheckedRemediationKey = "VaultSync tries again by itself. If this message stays, close VaultSync in the app switcher and open it again."

    /// The engine's texts as the bridge gives them (`folderNotItsDirectory`
    /// and `folderDirectoryUnchecked` in go/bridge/folderstorage.go). The
    /// suite against the real engine below holds them to the bridge.
    static let notItsDirectory = "folder directory is not the directory this folder synced in"
    static let unchecked = "folder directory could not be checked: read the file number of the marker's directory"

    /// What the check could not read is named after the colon, in the words
    /// of the read that failed: anything at all. None of it may decide the
    /// card — "permission denied" is no folder the app cannot access, and
    /// "timeout" no network error.
    static let uncheckedVariants = [
        unchecked,
        "folder directory could not be checked: read the record: permission denied",
        "folder directory could not be checked: read the anchor: i/o timeout",
        "folder directory could not be checked: read the record: sql: database is closed",
        "folder directory could not be checked: read the marker's file number",
    ]

    private static func status(_ reason: String, _ message: String) -> SyncthingManager.FolderStatusInfo {
        SyncthingManager.FolderStatusInfo(payload: .init(
            state: "error",
            stateChanged: "2026-12-03T10:00:00Z",
            completionPct: 100,
            globalBytes: 0,
            globalFiles: 1,
            localBytes: 0,
            localFiles: 1,
            needBytes: 0,
            needFiles: 0,
            inProgressBytes: 0,
            errorReason: reason,
            errorMessage: message,
            errorPath: "/private/var/mobile/Containers/Data/Application/0000/Documents/Vault",
            errorChanged: nil
        ))
    }

    // MARK: - The vault's card and page

    @Test("Another folder in the vault's place gets a card of its own, which says no more than the check found; #315's card keeps its title")
    func notItsDirectoryIsACardOfItsOwn() {
        let card = SyncUserError.fromFolderStatus(reason: "folder_not_its_directory", message: Self.notItsDirectory)
        #expect(card.category == .folderNotItsDirectory)
        #expect(card.title == L10n.tr(Self.titleKey))
        #expect(card.message == L10n.tr(Self.copyKey))
        // The check finds that the folder is not the one recorded, not
        // that it is a copy: the vault's own folder back from another
        // storage location gets this card too.
        #expect(!card.message.contains("is a copy"))
        #expect(!card.message.contains("most likely"))
        // The way on is in the text: no generic "retry" beside it.
        #expect(card.remediation.isEmpty)
        #expect(SyncUserError.troubleshootingURL(for: card)?.fragment == "a-different-folder-is-in-the-vaults-place")
        // A copy found where a vault's folder is gone, and selected (#315).
        let found = SyncUserError.folderIsACopy(explanation: "")
        #expect(found.title == L10n.tr("The Folder Found Is a Copy"))
        #expect(SyncUserError.troubleshootingURL(for: found)?.fragment == "the-folder-found-is-a-copy")
    }

    @Test("A check that could not be made gets a card of its own, never the copy's, whatever the read said", arguments: uncheckedVariants)
    func uncheckedIsACardOfItsOwn(message: String) {
        let card = SyncUserError.fromFolderStatus(reason: "folder_directory_unchecked", message: message)
        #expect(card.category == .folderUnchecked)
        #expect(card.title == L10n.tr(Self.uncheckedTitleKey))
        #expect(card.message == L10n.tr(Self.uncheckedKey))
        #expect(card.remediation == L10n.tr(Self.uncheckedRemediationKey))
        #expect(SyncUserError.troubleshootingURL(for: card)?.fragment == "folder-could-not-be-checked")
    }

    // MARK: - A rescan or a filter write the engine refused

    @Test("A refused rescan or filter write of a vault with another folder in its place says what the card says", arguments: [
        "rescan: folder directory is not the directory this folder synced in",
        // The bridge's own refusal of a filter write (directoryRefusal).
        "folder directory is not the directory this folder synced in",
    ])
    func refusedActOnACopyInPlace(raw: String) {
        let error = SyncUserError.from(rawMessage: raw, fallbackTitle: L10n.tr("Rescan Failed"))
        #expect(error.category == .folderNotItsDirectory)
        #expect(error.title == L10n.tr(Self.titleKey))
        #expect(error.message == L10n.tr(Self.copyKey))
        #expect(error.userVisibleDescription == L10n.tr(Self.copyKey))
    }

    @Test("A refused rescan or filter write of a folder that could not be checked says what its card says", arguments: uncheckedVariants.flatMap { text in
        ["rescan: \(text)", "check the folder's directory: \(text)", "set ignores: \(text)"]
    })
    func refusedActOnAnUncheckedFolder(raw: String) {
        let error = SyncUserError.from(rawMessage: raw, fallbackTitle: L10n.tr("Rescan Failed"))
        #expect(error.category == .folderUnchecked)
        #expect(error.title == L10n.tr(Self.uncheckedTitleKey))
        #expect(error.message == L10n.tr(Self.uncheckedKey))
        #expect(error.remediation == L10n.tr(Self.uncheckedRemediationKey))
    }

    // MARK: - What is offered

    @MainActor
    @Test("No rescan is offered for a vault with another folder in its place; one whose check could not be made may be tried again")
    func rescanIsOfferedOnlyWhereItCanHelp() throws {
        let manager = SyncthingManager()
        manager._testSetFolders(["copy", "unchecked"].map { id in
            SyncthingManager.FolderInfo(id: id, label: id, path: "/Obsidian/\(id)", type: "sendreceive", paused: false, deviceIDs: [])
        })
        manager._testSetFolderStatuses(["copy": Self.status("folder_not_its_directory", Self.notItsDirectory)])
        // A rescan asks the same check and is refused the same way.
        #expect(manager.hasRescanableFolderErrors == false)
        let page = try #require(manager.folderUserError(folderID: "copy"))
        #expect(page.category == .folderNotItsDirectory)
        #expect(page.message == L10n.tr(Self.copyKey))
        // Not a vault whose directory cannot be reached: no Reconnect card.
        #expect(manager.unreachableFolders.isEmpty)

        manager._testSetFolderStatuses([
            "copy": Self.status("folder_not_its_directory", Self.notItsDirectory),
            "unchecked": Self.status("folder_directory_unchecked", Self.unchecked),
        ])
        // The next check may read what this one could not.
        #expect(manager.hasRescanableFolderErrors)
        #expect(try #require(manager.folderUserError(folderID: "unchecked")).title == L10n.tr(Self.uncheckedTitleKey))
        #expect(manager.unreachableFolders.isEmpty)
    }

    @MainActor
    @Test("The errors card's rescan offer and its link count the vaults it lists; a folder that could not be checked never links to the reconnect section")
    func errorsCardCountsTheVaultsItLists() throws {
        let manager = SyncthingManager()
        manager._testSetFolders(["gone", "other-folder", "unchecked", "generic"].map { id in
            SyncthingManager.FolderInfo(id: id, label: id, path: "/Obsidian/\(id)", type: "sendreceive", paused: false, deviceIDs: [])
        })
        let statuses: [String: SyncthingManager.FolderStatusInfo] = [
            "gone": Self.status("folder_path_missing", "folder path missing"),
            "other-folder": Self.status("folder_not_its_directory", Self.notItsDirectory),
            "unchecked": Self.status("folder_directory_unchecked", Self.unchecked),
            "generic": Self.status("unknown_error", "something went wrong"),
        ]
        func card(_ ids: [String]) -> (listed: [String], rescan: Bool, link: String?) {
            manager._testSetFolderStatuses(statuses.filter { ids.contains($0.key) })
            return (manager.folderIDsOnTheErrorsCard, manager.hasRescanableFolderErrors, manager.folderErrorsTroubleshootingURL?.fragment)
        }

        // A vault whose folder is gone has its own card with Reconnect; it
        // brings neither the rescan nor the reconnect link back to a card
        // that lists only a vault with another folder in its place.
        let goneAndOther = card(["gone", "other-folder"])
        #expect(goneAndOther.listed == ["other-folder"])
        #expect(goneAndOther.rescan == false)
        #expect(goneAndOther.link == nil)
        #expect(manager.unresolvedIssues.first { $0.kind == .folderErrors }?.count == 1)

        let uncheckedOnly = card(["unchecked"])
        #expect(uncheckedOnly.rescan)
        #expect(uncheckedOnly.link == "folder-could-not-be-checked")

        let uncheckedAndGeneric = card(["unchecked", "generic"])
        #expect(uncheckedAndGeneric.rescan)
        #expect(uncheckedAndGeneric.link == nil)

        let otherAndGeneric = card(["other-folder", "generic"])
        #expect(otherAndGeneric.rescan)
        #expect(otherAndGeneric.link == nil)

        // As before: a vault a rescan may help, and nothing else.
        let genericOnly = card(["generic"])
        #expect(genericOnly.rescan)
        #expect(genericOnly.link == "bookmark-access-expired")
    }

    // MARK: - Removing such a vault

    /// A vault accepted through "Choose Vault…" remembers its folder name,
    /// and the name stands for consent to sync into the directory of that
    /// name (#52, decision 007). Removed while another folder lies in its
    /// place, the vault's share accepted again went into that folder
    /// without the question — the card's second way combined the share with
    /// what may be a copy (#331). Nothing here runs the engine.
    @MainActor
    private final class RemovalRig {
        let folderID = "issue329-removal-\(UUID().uuidString)"
        let suiteName = "issue329-removal-\(UUID().uuidString)"
        let defaults: UserDefaults
        let sandbox: URL
        let manager = SyncthingManager()
        let vaultManager = VaultManager()
        var root: URL { sandbox.appendingPathComponent("Obsidian", isDirectory: true) }
        var workPath: String { (root.path as NSString).appendingPathComponent("Work") }

        init() throws {
            defaults = UserDefaults(suiteName: suiteName)!
            sandbox = FileManager.default.temporaryDirectory
                .appendingPathComponent("issue329-removal-\(UUID().uuidString)", isDirectory: true)
            // The folder in the vault's place: notes, and a `.stfolder` of
            // its own.
            let work = root.appendingPathComponent("Work", isDirectory: true)
            try FileManager.default.createDirectory(
                at: work.appendingPathComponent(".stfolder", isDirectory: true),
                withIntermediateDirectories: true
            )
            try Data("an older note\n".utf8).write(to: work.appendingPathComponent("note.md"))
            manager._testUseRemoval(bridge: { _ in nil }, defaults: defaults)
            let token = manager._testBeginReconcile()
            manager._testFinishReconcile(token, finding: FolderPathReconciler.Outcome())
            vaultManager._testSetAccess(accessible: true, detectedVaults: [], obsidianDirectoryURL: root)
            ManualShareTargetStore.setTarget("Work", forFolder: folderID, underRoot: ManualShareTargetStore.rootKey(root.path))
        }

        /// The accept's own decision for the vault's share, offered again.
        func destination() -> ShareTargetDecision? {
            vaultManager.previewShareDestination(folderID: folderID, label: "Work", syncthingManager: manager)
        }

        func tearDown() {
            ManualShareTargetStore.forgetConsent(forFolder: folderID)
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: sandbox)
        }
    }

    @MainActor
    @Test("Removing a vault whose folder was refused, could not be checked, or whose state is not known makes its share ask before it goes into the folder in its place", arguments: [
        "folder_not_its_directory",
        "folder_directory_unchecked",
        "no status known",
    ])
    func removalAsksBeforeTheFolderInItsPlace(state: String) throws {
        let rig = try RemovalRig()
        defer { rig.tearDown() }
        #expect(rig.manager.pathSettlement.settled)
        if state != "no status known" {
            rig.manager._testSetFolderStatuses([rig.folderID: Self.status(state, state == "folder_not_its_directory" ? Self.notItsDirectory : Self.unchecked)])
        }
        // Until the removal, the remembered name stands for consent.
        #expect(rig.destination() == .path(rig.workPath))

        #expect(rig.manager.removeFolder(id: rig.folderID) == nil)
        #expect(rig.destination() == .requiresMergeConfirmation(path: rig.workPath, targetName: "Work"))
        // The name stays: the share still arrives under it, once asked.
        #expect(ManualShareTargetStore.target(forFolder: rig.folderID) == "Work")
    }

    @MainActor
    @Test("Removing a vault whose state is known and is no such refusal leaves its remembered folder name the consent (#52)")
    func removalOfAKnownVaultKeepsTheConsent() throws {
        let rig = try RemovalRig()
        defer { rig.tearDown() }
        rig.manager._testSetFolderStatuses([rig.folderID: SyncthingManager.FolderStatusInfo(payload: .init(
            state: "idle", stateChanged: "2026-12-03T10:00:00Z", completionPct: 100,
            globalBytes: 0, globalFiles: 1, localBytes: 0, localFiles: 1, needBytes: 0, needFiles: 0,
            inProgressBytes: 0, errorReason: nil, errorMessage: nil, errorPath: nil, errorChanged: nil
        ))])

        #expect(rig.manager.removeFolder(id: rig.folderID) == nil)
        #expect(rig.destination() == .path(rig.workPath))
    }

    // MARK: - The texts, in all four languages

    private struct Language {
        let code: String
        /// The word for a copy, which the text for a check that could not be
        /// made never uses: nothing was found out about the folder.
        let copy: String
        /// "the folder you selected": the person selected nothing here.
        let selected: String
    }

    private static let languages = [
        Language(code: "en", copy: "copy", selected: "you selected"),
        Language(code: "de", copy: "Kopie", selected: "ausgewählt"),
        Language(code: "es", copy: "copia", selected: "seleccionaste"),
        Language(code: "zh-Hans", copy: "副本", selected: "你选择"),
    ]

    @Test("Every language has the texts; none names a path or the marker; the check's never says copy; the copy's names Choose Vault… and no selection")
    func textsInEveryLanguage() throws {
        let keys = [Self.titleKey, Self.copyKey, Self.uncheckedTitleKey, Self.uncheckedKey, Self.uncheckedRemediationKey]
        for language in Self.languages {
            let strings = try TestSupport.localizedStrings(language.code)
            for key in keys {
                let text = try #require(strings[key], "\(language.code) has no text for: \(key)")
                #expect(!text.contains("/"), "\(language.code): \(text)")
                #expect(!text.localizedCaseInsensitiveContains("marker"), "\(language.code): \(text)")
                #expect(!text.contains("stfolder"), "\(language.code): \(text)")
            }
            // Neither the check's card nor the other folder's title says
            // copy: the title is read as what was found.
            for key in [Self.titleKey, Self.uncheckedTitleKey, Self.uncheckedKey, Self.uncheckedRemediationKey] {
                let text = try #require(strings[key])
                #expect(!text.localizedCaseInsensitiveContains(language.copy), "\(language.code): \(text)")
            }
            let copy = try #require(strings[Self.copyKey])
            let chooseVault = try #require(strings["Choose Vault…"])
            #expect(copy.contains(chooseVault), "\(language.code) does not name \(chooseVault): \(copy)")
            #expect(!copy.contains(language.selected), "\(language.code): \(copy)")
        }
    }

    // MARK: - The design preview

    @MainActor
    @Test("The design preview shows each card, on the Sync tab and on the vault's page", arguments: [
        ("copy-in-place", titleKey),
        ("copy-in-place-page", titleKey),
        ("folder-unchecked", uncheckedTitleKey),
        ("folder-unchecked-page", uncheckedTitleKey),
    ])
    func designPreviewShowsTheCard(screen: String, title: String) throws {
        #expect(DesignPreviewFixture.Screen(rawValue: screen) != nil)
        let defaults = UserDefaults.standard
        defaults.set(screen, forKey: "design-preview-screen")
        defer { defaults.removeObject(forKey: "design-preview-screen") }
        let manager = SyncthingManager()
        DesignPreviewFixture.seed(syncthingManager: manager, vaultManager: VaultManager())
        let card = try #require(manager.folderUserError(folderID: DesignPreviewFixture.workID))
        #expect(card.title == L10n.tr(title))
    }
}

extension EngineBridgeSuites {
    /// #329 through the real engine. The texts the app matches are the
    /// bridge's, so only a run against it shows that the app recognises
    /// them: in the folder's status, in a refused rescan and in a refused
    /// write of the folder's filters.
    @Suite("The engine's refusals of a vault's folder reach its card in its words (#329)")
    struct Issue329RefusalsThroughTheBridgeTests {

        @MainActor
        private final class Rig {
            let folderID = "issue329-\(UUID().uuidString)"
            let sandbox: URL
            var own: URL { sandbox.appendingPathComponent("selected/Vault", isDirectory: true) }
            var stfolder: URL { own.appendingPathComponent(".stfolder", isDirectory: true) }
            /// Where the vault's own `.stfolder` waits while a copy's lies
            /// in its place: moved, so it keeps its file number.
            var kept: URL { sandbox.appendingPathComponent("kept-stfolder", isDirectory: true) }

            /// One vault with an indexed note, recorded by the reconcile
            /// once its marker is there — the record the engine's check
            /// holds the folder to (decision 084).
            init() async throws {
                TestSupport.resetSyncthingState()
                #expect(SyncBridgeService.startSyncthing(configDir: TestSupport.syncthingConfigPath()) == nil)
                sandbox = FileManager.default.temporaryDirectory
                    .appendingPathComponent("issue329-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
                #expect(SyncBridgeService.addFolder(id: folderID, label: "Vault", path: own.path) == nil)
                try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: own))
                SyncBridgeService.noteFolderStorage()
                try Data("first version\n".utf8).write(to: own.appendingPathComponent("note.md"))
                try await scanUntilIndexed(files: 1)
            }

            func tearDown() {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stfolder.path)
                TestSupport.resetSyncthingState()
                try? FileManager.default.removeItem(at: sandbox)
            }

            func scanUntilIndexed(files: Int) async throws {
                for _ in 0..<100 {
                    _ = SyncBridgeService.rescanFolder(folderID: folderID)
                    if SyncBridgeService.getFolderStatus(folderID: folderID)?.localFiles == files {
                        return
                    }
                    try await Task.sleep(for: .milliseconds(50))
                }
                Issue.record("the folder never indexed \(files) file(s)")
            }

            /// Rescans until the engine's status for the folder carries
            /// `reason`, or is idle without an error for nil.
            func status(reason: String?) async -> SyncBridgeService.FolderStatusPayload? {
                for _ in 0..<100 {
                    _ = SyncBridgeService.rescanFolder(folderID: folderID)
                    if let status = SyncBridgeService.getFolderStatus(folderID: folderID),
                       status.errorReason == reason,
                       reason != nil || status.state == "idle" {
                        return status
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                return nil
            }

            func writeFilters(_ patterns: [String]) -> String? {
                let json = (try? JSONEncoder().encode(patterns)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
                return SyncBridgeService.setFolderIgnores(folderID: folderID, ignoresJSON: json)
            }

            /// The vault's card and the rescan offer, from the engine's own
            /// status of the folder.
            func manager(with status: SyncBridgeService.FolderStatusPayload) -> SyncthingManager {
                let manager = SyncthingManager()
                manager._testSetFolderStatuses([folderID: SyncthingManager.FolderStatusInfo(payload: status)])
                return manager
            }

        /// A manager over the running engine, as the app holds it: what a
        /// return to the app asks the engine, and what it raises.
        func adoptingManager() -> SyncthingManager {
            BackgroundSyncService.lifecycleLock.withLock { $0.releaseForeground() }
            let manager = SyncthingManager()
            #expect(manager.adoptRunningEngine())
            return manager
        }
        }

        @MainActor
        @Test("Another .stfolder in the vault's place: its status, a rescan and a filter write give the copy card; with its own back, the card goes")
        func copyInItsOwnPlace() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }

            // What a copy put in the vault's place brings along: a
            // `.stfolder` of its own. The vault's own is kept aside.
            let copied = rig.own.appendingPathComponent(".stfolder-copy", isDirectory: true)
            try FileManager.default.copyItem(at: rig.stfolder, to: copied)
            try FileManager.default.moveItem(at: rig.stfolder, to: rig.kept)
            try FileManager.default.moveItem(at: copied, to: rig.stfolder)

            let refused = try #require(await rig.status(reason: "folder_not_its_directory"))
            let card = SyncUserError.fromFolderStatus(reason: refused.errorReason, message: refused.errorMessage)
            #expect(card.category == .folderNotItsDirectory)
            #expect(card.message == L10n.tr(Issue329CopyInItsOwnPlaceTests.copyKey))

            let rescan = try #require(SyncBridgeService.rescanFolder(folderID: rig.folderID))
            #expect(SyncUserError.from(rawMessage: rescan).category == .folderNotItsDirectory, "\(rescan)")
            // What the vault page's Rescan Vault row shows for that refusal:
            // the card's words, not a missing folder.
            #expect(
                SyncUserError.from(rawMessage: rescan, fallbackTitle: L10n.tr("Rescan Failed")).userVisibleDescription
                    == L10n.tr(Issue329CopyInItsOwnPlaceTests.copyKey),
                "\(rescan)"
            )
            let filters = try #require(rig.writeFilters(["*.tmp"]))
            #expect(SyncUserError.from(rawMessage: filters).category == .folderNotItsDirectory, "\(filters)")

            let manager = rig.manager(with: refused)
            #expect(manager.folderUserError(folderID: rig.folderID)?.category == .folderNotItsDirectory)
            #expect(manager.hasRescanableFolderErrors == false)

            // The vault's own `.stfolder` back in its place: the engine goes
            // on by itself, and the card is gone.
            try FileManager.default.removeItem(at: rig.stfolder)
            try FileManager.default.moveItem(at: rig.kept, to: rig.stfolder)
            let back = try #require(await rig.status(reason: nil))
            #expect(rig.manager(with: back).folderUserError(folderID: rig.folderID) == nil)
        }

        @MainActor
        @Test("A .stfolder the check cannot read: its status, a rescan and a filter write give the card for a check that could not be made")
        func checkThatCouldNotBeMade() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }

            // The engine finds the entry, and the check cannot open it.
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: rig.stfolder.path)

            let refused = try #require(await rig.status(reason: "folder_directory_unchecked"))
            let title = L10n.tr(Issue329CopyInItsOwnPlaceTests.uncheckedTitleKey)
            let card = SyncUserError.fromFolderStatus(reason: refused.errorReason, message: refused.errorMessage)
            #expect(card.title == title)

            let rescan = try #require(SyncBridgeService.rescanFolder(folderID: rig.folderID))
            #expect(SyncUserError.from(rawMessage: rescan).title == title, "\(rescan)")
            #expect(
                SyncUserError.from(rawMessage: rescan, fallbackTitle: L10n.tr("Rescan Failed")).message
                    == L10n.tr(Issue329CopyInItsOwnPlaceTests.uncheckedKey),
                "\(rescan)"
            )
            let filters = try #require(rig.writeFilters(["*.tmp"]))
            #expect(SyncUserError.from(rawMessage: filters).title == title, "\(filters)")

            // A rescan may get the next check through.
            #expect(rig.manager(with: refused).hasRescanableFolderErrors)

            // Readable again: the engine goes on by itself.
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rig.stfolder.path)
            let back = try #require(await rig.status(reason: nil))
            #expect(rig.manager(with: back).folderUserError(folderID: rig.folderID) == nil)
        }

        static let earlierErrorText = "dial tcp 192.0.2.1:22000: i/o timeout"

        /// What an earlier request left raised: a network error, which the
        /// refused rescans of this one must not leave in place.
        @MainActor
        static func plantAnEarlierError(on manager: SyncthingManager) -> SyncUserError {
            let earlier = SyncUserError.from(rawMessage: earlierErrorText, fallbackTitle: L10n.tr("Could Not Start Sync"))
            manager._testRaise(error: earlierErrorText, userError: earlier)
            #expect(manager.userError == earlier)
            return earlier
        }

        /// A return to the app asks the engine to rescan every vault, and
        /// when every rescan is refused the last refusal was raised above
        /// the vault cards as "Could Not Start Sync — VaultSync reported an
        /// unexpected error." For such a vault the refusal belongs to its
        /// card: what is raised, if anything, says the card's own words —
        /// nothing at all once the fix for #374 leaves such refusals to the
        /// card — and nothing stays once the vault's own folder is back.
        /// An error an earlier request raised is planted first: a request
        /// that reached the engine and had every rescan refused replaces it
        /// with the card's words or clears it, with the fix for #374 or
        /// without, and only a request that never asked the engine leaves it.
        @MainActor
        @Test("A return to the app over another folder in a vault's place raises nothing but the card's words, and nothing stays once its own folder is back")
        func foregroundSyncOverACopyInPlace() async throws {
            let rig = try await Rig()
            let manager = rig.adoptingManager()
            defer { manager.stop(); rig.tearDown() }

            let copied = rig.own.appendingPathComponent(".stfolder-copy", isDirectory: true)
            try FileManager.default.copyItem(at: rig.stfolder, to: copied)
            try FileManager.default.moveItem(at: rig.stfolder, to: rig.kept)
            try FileManager.default.moveItem(at: copied, to: rig.stfolder)
            _ = try #require(await rig.status(reason: "folder_not_its_directory"))

            let earlier = Self.plantAnEarlierError(on: manager)
            await manager.performForegroundSync()
            #expect(manager.userError != earlier, "the request never asked the engine")
            #expect(manager.error != Self.earlierErrorText)
            if let raised = manager.userError {
                #expect(raised.category == .folderNotItsDirectory, "\(manager.error ?? "")")
                #expect(raised.title == L10n.tr(Issue329CopyInItsOwnPlaceTests.titleKey))
                #expect(raised.message == L10n.tr(Issue329CopyInItsOwnPlaceTests.copyKey))
            }

            try FileManager.default.removeItem(at: rig.stfolder)
            try FileManager.default.moveItem(at: rig.kept, to: rig.stfolder)
            _ = try #require(await rig.status(reason: nil))
            await manager.performForegroundSync()
            #expect(manager.userError == nil, "still raised: \(manager.userError?.title ?? "")")
            #expect(manager.error == nil)
        }

        @MainActor
        @Test("A return to the app over a vault whose check could not be made raises nothing but that card's words, and nothing stays once it can be checked")
        func foregroundSyncOverAnUncheckedFolder() async throws {
            let rig = try await Rig()
            let manager = rig.adoptingManager()
            defer { manager.stop(); rig.tearDown() }

            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: rig.stfolder.path)
            _ = try #require(await rig.status(reason: "folder_directory_unchecked"))

            let earlier = Self.plantAnEarlierError(on: manager)
            await manager.performForegroundSync()
            #expect(manager.userError != earlier, "the request never asked the engine")
            #expect(manager.error != Self.earlierErrorText)
            if let raised = manager.userError {
                #expect(raised.category == .folderUnchecked, "\(manager.error ?? "")")
                #expect(raised.title == L10n.tr(Issue329CopyInItsOwnPlaceTests.uncheckedTitleKey))
                #expect(raised.message == L10n.tr(Issue329CopyInItsOwnPlaceTests.uncheckedKey))
            }

            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rig.stfolder.path)
            _ = try #require(await rig.status(reason: nil))
            await manager.performForegroundSync()
            #expect(manager.userError == nil, "still raised: \(manager.userError?.title ?? "")")
            #expect(manager.error == nil)
        }
    }
}
