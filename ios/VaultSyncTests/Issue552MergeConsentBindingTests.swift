import Foundation
import Testing
@testable import VaultSync

/// A yes to the merge question is consent for the folder the question named,
/// and for no other (#552, safety rule 7). The accept places the share again
/// when the yes arrives; a share that would now go elsewhere is not accepted.
@Suite("A yes to the merge question holds only for the folder it named (#552)")
struct Issue552MergeConsentBindingTests {

    private let identity: (String) -> String = { $0 }

    private func decide(
        root: String = "/Obsidian",
        name: String = "Notes",
        manualTarget: String? = nil,
        consented: Bool = false,
        occupied: Set<String> = [],
        confirmedPath: String? = nil,
        listings: [String: [String]]
    ) -> ShareTargetDecision {
        VaultManager.resolveAcceptPath(
            manualTarget: manualTarget,
            manualTargetConsented: consented,
            rawRoot: root,
            rootIsVault: false,
            folderName: name,
            occupiedCanonLower: Set(occupied.map { $0.lowercased() }),
            confirmedPath: confirmedPath,
            canonicalize: identity,
            listingFor: { listings[$0] }
        )
    }

    private func afterTheYes(for question: String, _ decision: ShareTargetDecision) -> ConfirmedPlacement {
        VaultManager.placementAfterConfirmation(confirmedPath: question, decision: decision)
    }

    @Test("A yes with nothing changed opens the folder the question named")
    func aYesWithNothingChanged() {
        let listings = ["/Obsidian/Notes": ["a.md"]]
        #expect(decide(listings: listings) == .requiresMergeConfirmation(path: "/Obsidian/Notes", targetName: "Notes"))

        let decision = decide(confirmedPath: "/Obsidian/Notes", listings: listings)
        #expect(decision == .path("/Obsidian/Notes"))
        #expect(afterTheYes(for: "/Obsidian/Notes", decision) == .holds)
    }

    @Test("Another vault took \"Notes\" while the question was open: the yes for \"Notes\" opens no \"Notes (2)\"")
    func aYesForNotesOpensNoNumberedFolder() {
        // "Notes (2)" holds someone else's note.
        let withFiles = decide(
            occupied: ["/Obsidian/Notes"],
            confirmedPath: "/Obsidian/Notes",
            listings: ["/Obsidian/Notes": ["a.md"], "/Obsidian/Notes (2)": ["b.md"]]
        )
        #expect(withFiles == .requiresMergeConfirmation(path: "/Obsidian/Notes (2)", targetName: "Notes (2)"))
        #expect(afterTheYes(for: "/Obsidian/Notes", withFiles) == .changed(targetName: "Notes (2)", holdsFiles: true))

        // "Notes (2)" does not exist: the accept would make it.
        let missing = decide(
            occupied: ["/Obsidian/Notes"],
            confirmedPath: "/Obsidian/Notes",
            listings: ["/Obsidian/Notes": ["a.md"]]
        )
        #expect(missing == .path("/Obsidian/Notes (2)"))
        #expect(afterTheYes(for: "/Obsidian/Notes", missing) == .changed(targetName: "Notes (2)", holdsFiles: false))
    }

    @Test("A folder under the share's earlier name appears while the question is open: the yes does not follow the share there (#320)")
    func aYesDoesNotFollowTheEarlierName() {
        let ruleName = "Notes"
        let earlierName = "No" + String(Unicode.Scalar(0x200B as UInt32)!) + "tes"
        let earlier = "/Obsidian/" + earlierName
        var onDisk: Set<String> = ["/Obsidian/Notes"]
        var listings = ["/Obsidian/Notes": ["a.md"]]
        func folderName() -> String {
            VaultManager.placedShareFolderName(
                ruleName: ruleName,
                earlierName: earlierName,
                rawRoot: "/Obsidian",
                occupiedCanonLower: [],
                canonicalize: identity,
                directoryExists: { onDisk.contains($0) }
            )
        }

        let asked = decide(name: folderName(), listings: listings)
        #expect(asked == .requiresMergeConfirmation(path: "/Obsidian/Notes", targetName: "Notes"))

        onDisk.insert(earlier)
        listings[earlier] = ["c.md"]
        let decision = decide(name: folderName(), confirmedPath: "/Obsidian/Notes", listings: listings)
        guard case .requiresMergeConfirmation(let path, _) = decision else {
            Issue.record("expected the folder under the earlier name to be asked about, got \(decision)")
            return
        }
        #expect(VaultManager.samePath(path, earlier))
        #expect(afterTheYes(for: "/Obsidian/Notes", decision) == .changed(targetName: earlierName, holdsFiles: true))
    }

    @Test("You gave VaultSync access to another folder while the question was open: the yes opens nothing under it (decision 060)")
    func aYesUnderAnotherSelectedFolder() {
        let decision = decide(
            root: "/Other",
            confirmedPath: "/Obsidian/Notes",
            listings: ["/Obsidian/Notes": ["a.md"], "/Other/Notes": ["b.md"]]
        )
        #expect(decision == .requiresMergeConfirmation(path: "/Other/Notes", targetName: "Notes"))
        #expect(afterTheYes(for: "/Obsidian/Notes", decision) == .changed(targetName: "Notes", holdsFiles: true))
    }

    @Test("The folder you gave VaultSync access to, spelled in another Unicode form or case: the yes is for the bytes the question named")
    func anotherSpellingOfTheSelectedFolder() {
        let composed = "/Obsidian/Caf" + String(Unicode.Scalar(0xE9 as UInt32)!)
        let decomposed = "/Obsidian/Cafe" + String(Unicode.Scalar(0x301 as UInt32)!)
        // Swift's == takes the two for one string; the bridge's Go == does not.
        #expect(composed == decomposed)
        #expect(!VaultManager.samePath(composed, decomposed))

        let question = composed + "/Notes"
        for root in [decomposed, composed.lowercased()] {
            let decision = decide(root: root, confirmedPath: question, listings: [root + "/Notes": ["a.md"]])
            #expect(afterTheYes(for: question, decision) == .changed(targetName: "Notes", holdsFiles: true), "\(Array(root.utf8))")
        }
        let same = decide(root: composed, confirmedPath: question, listings: [question: ["a.md"]])
        #expect(afterTheYes(for: question, same) == .holds)
    }

    @Test("A recorded target chosen while VaultSync had access to another folder: the yes for its path opens it")
    func aYesForAnUnconsentedRecordedTarget() {
        let listings = ["/Obsidian/Personal": ["a.md"]]
        #expect(decide(manualTarget: "Personal", listings: listings)
            == .requiresMergeConfirmation(path: "/Obsidian/Personal", targetName: "Personal"))

        let decision = decide(manualTarget: "Personal", confirmedPath: "/Obsidian/Personal", listings: listings)
        #expect(decision == .path("/Obsidian/Personal"))
        #expect(afterTheYes(for: "/Obsidian/Personal", decision) == .holds)
    }

    @Test("Recorded consent opens its own target without a question, and only for its own share")
    func recordedConsentOpensOnlyItsOwnTarget() {
        let listings = ["/Obsidian/Personal": ["a.md"]]
        #expect(decide(manualTarget: "Personal", consented: true, listings: listings) == .path("/Obsidian/Personal"))
        // A second share labelled like the target, without a record, is asked.
        #expect(decide(name: "Personal", listings: listings)
            == .requiresMergeConfirmation(path: "/Obsidian/Personal", targetName: "Personal"))
    }

    @Test("The bridge receives the question's path whenever there is one, also beside recorded consent")
    func theBridgeReceivesTheQuestionsPath() {
        #expect(VaultManager.bridgeConsent(path: "/Obsidian/Notes", manualTargetConsented: false, confirmedPath: "/Obsidian/Notes")
            == "/Obsidian/Notes")
        #expect(VaultManager.bridgeConsent(path: "/Obsidian/Personal", manualTargetConsented: true, confirmedPath: "/Obsidian/Notes")
            == "/Obsidian/Notes")
        #expect(VaultManager.bridgeConsent(path: "/Obsidian/Personal", manualTargetConsented: true, confirmedPath: nil)
            == "/Obsidian/Personal")
        #expect(VaultManager.bridgeConsent(path: "/Obsidian/Notes", manualTargetConsented: false, confirmedPath: nil) == nil)
    }
}

/// The yes and what follows it in the coordinator (#552).
@MainActor
@Suite("A yes that finds the share placed elsewhere accepts nothing and reports it once (#552)")
struct Issue552CoordinatorTests {

    private static let offer = SyncthingManager.PendingFolderInfo(id: "f1", label: "Notes", offeredBy: [])

    @MainActor
    private final class Recorder {
        var accepts: [String?] = []
        var outcome: PendingShareAcceptOutcome = .needsMergeConfirmation(path: "/Obsidian/Notes", targetName: "Notes")
        var holdsEarlierCopy = false
    }

    private static func coordinator(_ recorder: Recorder) -> ShareAcceptCoordinator {
        ShareAcceptCoordinator(environment: ShareAcceptCoordinator.Environment(
            settled: { true },
            vaultAccessible: { true },
            pendingFolders: { [offer] },
            autoAcceptEligible: { [offer] },
            accept: { _, confirmedPath in
                recorder.accepts.append(confirmedPath)
                return recorder.outcome
            },
            acceptIntoTarget: { _, _ in nil },
            ignorePendingFolder: { _ in },
            selectedFolderHoldsEarlierCopy: { recorder.holdsEarlierCopy }
        ))
    }

    private static let alertTitle = "Nothing Was Combined"
    private static let alertMessage = "The folder this vault would sync into changed while the question was open, so VaultSync did not accept the share. Its row under Pending Shares names the folder it would sync into now."

    @Test("The question keeps the path it named, and the yes hands that path to the accept")
    func theYesCarriesTheQuestionsPath() throws {
        let recorder = Recorder()
        let c = Self.coordinator(recorder)
        c.accept(Self.offer, source: .manual)
        let request = try #require(c.pendingMergeConfirmation)
        #expect(request.path == "/Obsidian/Notes")
        recorder.outcome = .accepted
        c.confirmMergeAccept(request)
        #expect(recorder.accepts == [nil, "/Obsidian/Notes"])
        #expect(c.noteAlert == nil)
    }

    @Test("Placed in another folder that is empty: no second question, one alert, and the row names the folder")
    func changedToAnEmptyFolder() throws {
        let recorder = Recorder()
        let c = Self.coordinator(recorder)
        c.accept(Self.offer, source: .manual)
        let request = try #require(c.pendingMergeConfirmation)
        recorder.outcome = .placementChanged(targetName: "Notes (2)", holdsFiles: false)
        c.confirmMergeAccept(request)

        #expect(recorder.accepts == [nil, "/Obsidian/Notes"])
        #expect(c.pendingMergeConfirmation == nil)
        #expect(c.alertMessage == nil)
        #expect(c.noteAlert == ShareAcceptNote(title: L10n.tr(Self.alertTitle), message: L10n.tr(Self.alertMessage)))
        let row = try #require(c.pendingShareFailures["f1"])
        #expect(row.message == L10n.fmt("This vault would now sync into the folder “%@”.", "Notes (2)"))
        #expect(row.remediation == L10n.tr("Tap \"Review and Accept\" to decide, or \"Choose Vault…\" to pick a different location."))

        // The share waits for the user: the automatic pass does not accept
        // it, and the Add Hub sheet and onboarding read a decision waiting.
        c.runAutomaticPass()
        #expect(recorder.accepts.count == 2)
        #expect(HubShareHandoff.status(
            folderID: "f1",
            configuredFolderIDs: [],
            pendingFolderIDs: ["f1"],
            autoAcceptEligibleIDs: ["f1"],
            recordedFailureIDs: Set(c.pendingShareFailures.keys),
            obsidianConnected: true
        ) == .needsDecision)
    }

    @Test("Placed in another folder that holds files: the row is the one a question for that folder leaves, in both of its texts")
    func changedToAFolderWithFiles() throws {
        for holdsEarlierCopy in [false, true] {
            let asked = Recorder()
            asked.holdsEarlierCopy = holdsEarlierCopy
            asked.outcome = .needsMergeConfirmation(path: "/Obsidian/Notes (2)", targetName: "Notes (2)")
            let reference = Self.coordinator(asked)
            reference.runAutomaticPass()
            let expected = try #require(reference.pendingShareFailures["f1"])

            let recorder = Recorder()
            recorder.holdsEarlierCopy = holdsEarlierCopy
            let c = Self.coordinator(recorder)
            c.accept(Self.offer, source: .manual)
            let request = try #require(c.pendingMergeConfirmation)
            recorder.outcome = .placementChanged(targetName: "Notes (2)", holdsFiles: true)
            c.confirmMergeAccept(request)

            #expect(c.pendingMergeConfirmation == nil)
            #expect(c.noteAlert == ShareAcceptNote(title: L10n.tr(Self.alertTitle), message: L10n.tr(Self.alertMessage)))
            #expect(c.pendingShareFailures["f1"] == expected)
            c.runAutomaticPass()
            #expect(recorder.accepts.count == 2)
        }
    }

    @Test("The automatic pass, a tap and Review and Accept carry no confirmed path")
    func onlyTheYesCarriesAPath() {
        let recorder = Recorder()
        recorder.outcome = .accepted
        let c = Self.coordinator(recorder)
        c.runAutomaticPass()
        c.accept(Self.offer, source: .manual)
        c.retry(Self.offer)
        #expect(recorder.accepts == [nil, nil, nil])
    }
}

extension EngineBridgeSuites {
    /// The same through the live accept and the bridge.
    @Suite("A real yes combines the share with the folder the question named, and no other (#552)")
    struct Issue552MergeConsentThroughTheBridgeTests {

        private struct BridgeFolder: Decodable {
            let id: String
            let path: String
        }

        @MainActor
        private final class Rig {
            let syncthingManager: SyncthingManager
            let vaultManager = VaultManager()
            let sandbox = FileManager.default.temporaryDirectory
                .appendingPathComponent("issue552-\(UUID().uuidString)", isDirectory: true)
            let root: URL
            private var folderIDs: [String] = []

            init() throws {
                TestSupport.resetSyncthingState()
                BackgroundSyncService.lifecycleLock.withLock { $0.releaseForeground() }
                try #require(SyncBridgeService.startSyncthing(configDir: TestSupport.syncthingConfigPath()) == nil)
                syncthingManager = SyncthingManager()
                try #require(syncthingManager.adoptRunningEngine())
                root = sandbox
                    .appendingPathComponent("Containers/Data/Application/\(UUID().uuidString)/Documents", isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                vaultManager._testSetAccess(accessible: true, detectedVaults: [], obsidianDirectoryURL: root)
            }

            func share(_ label: String) -> SyncthingManager.PendingFolderInfo {
                let id = "issue552-\(UUID().uuidString)"
                folderIDs.append(id)
                return SyncthingManager.PendingFolderInfo(id: id, label: label, offeredBy: [])
            }

            func accept(_ share: SyncthingManager.PendingFolderInfo, confirmedPath: String? = nil) -> PendingShareAcceptOutcome {
                vaultManager.acceptPendingShare(folder: share, syncthingManager: syncthingManager, confirmedPath: confirmedPath)
            }

            func folderWithANote(_ name: String) throws -> URL {
                let folder = root.appendingPathComponent(name, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                try Data("# \(name)\n".utf8).write(to: folder.appendingPathComponent("note.md"))
                return folder
            }

            func configured(_ folderID: String) -> BridgeFolder? {
                let data = Data(SyncBridgeService.getFoldersJSON().utf8)
                let folders = (try? JSONDecoder().decode([BridgeFolder].self, from: data)) ?? []
                return folders.first { $0.id == folderID }
            }

            func tearDown() {
                syncthingManager.stop()
                TestSupport.resetSyncthingState()
                for id in folderIDs {
                    FolderPathReconciler.removeRel(forFolder: id)
                    ManualShareTargetStore.forgetConsent(forFolder: id)
                }
                try? FileManager.default.removeItem(at: sandbox)
            }
        }

        /// Asked about "Notes", the yes arrives once another vault syncs in
        /// "Notes": placed again, the share would go to "Notes (2)".
        @MainActor
        private func yesAfterAnotherVaultTookNotes(numberedHoldsFiles: Bool) async throws {
            let rig = try Rig()
            defer { rig.tearDown() }
            let notes = try rig.folderWithANote("Notes")
            let share = rig.share("Notes")
            guard case .needsMergeConfirmation(let question, "Notes") = rig.accept(share) else {
                Issue.record("expected the merge question about \"Notes\"")
                return
            }

            // While the question is open, another vault starts syncing in "Notes".
            let other = rig.share("Notes")
            guard case .needsMergeConfirmation(let otherQuestion, _) = rig.accept(other) else {
                Issue.record("expected the merge question for the other vault")
                return
            }
            #expect(rig.accept(other, confirmedPath: otherQuestion) == .accepted)
            try #require(await TestSupport.waitForFolderMarker(folderID: other.id, in: notes))
            let numbered = rig.root.appendingPathComponent("Notes (2)", isDirectory: true)
            if numberedHoldsFiles {
                _ = try rig.folderWithANote("Notes (2)")
            }

            let outcome = rig.accept(share, confirmedPath: question)
            #expect(outcome == .placementChanged(targetName: "Notes (2)", holdsFiles: numberedHoldsFiles))
            #expect(rig.configured(share.id) == nil, "the share was configured, outcome \(outcome)")
            if numberedHoldsFiles {
                #expect(!FileManager.default.fileExists(atPath: numbered.appendingPathComponent(".stfolder").path))
            } else {
                #expect(!FileManager.default.fileExists(atPath: numbered.path), "\"Notes (2)\" was made, outcome \(outcome)")
            }
        }

        @MainActor
        @Test("S1: the yes for \"Notes\" does not accept the share into a \"Notes (2)\" that holds files")
        func theYesOpensNoNumberedFolderWithFiles() async throws {
            try await yesAfterAnotherVaultTookNotes(numberedHoldsFiles: true)
        }

        @MainActor
        @Test("S2: the yes for \"Notes\" does not make a \"Notes (2)\" and sync the share there")
        func theYesMakesNoNumberedFolder() async throws {
            try await yesAfterAnotherVaultTookNotes(numberedHoldsFiles: false)
        }

        @MainActor
        @Test("A yes with nothing changed syncs the share in the folder the question named")
        func theYesOpensTheNamedFolder() async throws {
            let rig = try Rig()
            defer { rig.tearDown() }
            let notes = try rig.folderWithANote("Notes")
            let share = rig.share("Notes")
            guard case .needsMergeConfirmation(let question, "Notes") = rig.accept(share) else {
                Issue.record("expected the merge question about \"Notes\"")
                return
            }
            #expect(rig.accept(share, confirmedPath: question) == .accepted)
            try #require(await TestSupport.waitForFolderMarker(folderID: share.id, in: notes))
            let folder = try #require(rig.configured(share.id))
            #expect(FolderPathReconciler.canonical(folder.path) == FolderPathReconciler.canonical(notes.path))
        }

        @MainActor
        @Test("Through the live coordinator, the yes syncs the share in the folder the question named")
        func theLiveYesOpensTheNamedFolder() async throws {
            let rig = try Rig()
            defer { rig.tearDown() }
            let notes = try rig.folderWithANote("Notes")
            let share = rig.share("Notes")
            // The live coordinator accepts only on settled paths (decision 008).
            await rig.syncthingManager.reconcileFolderPaths(obsidianRoot: rig.root.path).value
            try #require(rig.syncthingManager.pathSettlement.settled)
            let coordinator = ShareAcceptCoordinator(
                environment: .live(syncthingManager: rig.syncthingManager, vaultManager: rig.vaultManager)
            )

            coordinator.accept(share, source: .manual)
            let request = try #require(coordinator.pendingMergeConfirmation, "the tap asked no question")
            coordinator.confirmMergeAccept(request)

            // The live environment hands the question's path to the accept,
            // so the yes is not asked again.
            #expect(coordinator.pendingMergeConfirmation == nil, "the yes asked again")
            #expect(coordinator.pendingShareFailures[share.id] == nil)
            try #require(rig.configured(share.id) != nil, "the share was not accepted")
            try #require(await TestSupport.waitForFolderMarker(folderID: share.id, in: notes))
            let folder = try #require(rig.configured(share.id))
            #expect(FolderPathReconciler.canonical(folder.path) == FolderPathReconciler.canonical(notes.path))
        }

        @MainActor
        @Test("Recorded consent under the folder you gave VaultSync access to syncs the share in its own target, with no question")
        func recordedConsentNeedsNoQuestion() async throws {
            let rig = try Rig()
            defer { rig.tearDown() }
            let personal = try rig.folderWithANote("Personal")
            let share = rig.share("Shared")
            ManualShareTargetStore.setTarget("Personal", forFolder: share.id, underRoot: ManualShareTargetStore.rootKey(rig.root.path))
            #expect(rig.accept(share) == .accepted)
            try #require(await TestSupport.waitForFolderMarker(folderID: share.id, in: personal))
            let folder = try #require(rig.configured(share.id))
            #expect(FolderPathReconciler.canonical(folder.path) == FolderPathReconciler.canonical(personal.path))
        }
    }
}
