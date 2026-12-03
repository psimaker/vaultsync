import Foundation
import os
import Testing
@testable import VaultSync

/// An accept still queued in the engine when the bridge's wait ends lands
/// later. The app showed it as a failure — "Could Not Accept Share" — a
/// second tap sent a second accept of the same share, and a landing was
/// never seen as the accept having worked (#341). The bridge now answers
/// such an accept with its own text and keeps it apart until the engine has
/// taken it (`TestIssue341_…` in the bridge suite). Here: the app keeps the
/// share waiting for that accept — no failure anywhere, no second accept —
/// and settles it once the engine has taken it: landed, it is the accept
/// having worked; refused, the share is an ordinary pending one again. The
/// bridge is replaced, never the engine run; the records live in defaults of
/// the test's own or under folder IDs of its own.
@MainActor
@Suite("An accept the engine has not confirmed waits, and is never shown as a failure (#341)")
struct Issue341AcceptNotConfirmedTests {

    private static let notConfirmed = SyncBridgeService.folderAcceptNotConfirmedError

    @MainActor
    fileprivate final class Rig {
        let suiteName = "issue341-accept-\(UUID().uuidString)"
        let defaults: UserDefaults
        let folderID = "issue341-\(UUID().uuidString)"
        let manager = SyncthingManager()
        let vaultManager = VaultManager()
        let sandbox: URL
        let root: URL
        /// What the bridge answers the next accept with.
        var answer: String? = SyncBridgeService.folderAcceptNotConfirmedError
        private(set) var acceptsSent = 0
        /// Whether the engine still holds the accept in its queue.
        var inFlight = true
        /// The folders the engine has configured: ID and path.
        var configured: [(id: String, path: String)] = []
        /// How often the manager asked for the vaults to be read again.
        private(set) var scans = 0

        init() throws {
            defaults = UserDefaults(suiteName: suiteName)!
            sandbox = FileManager.default.temporaryDirectory
                .appendingPathComponent("issue341-accept-\(UUID().uuidString)", isDirectory: true)
            root = sandbox.appendingPathComponent("Obsidian", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            manager._testUseRemoval(bridge: { _ in nil }, defaults: defaults)
            manager._testUseAccept { [unowned self] _ in
                self.acceptsSent += 1
                return self.answer
            }
            manager._testUseAcceptInFlight { [unowned self] _ in self.inFlight }
            manager._testUseFolderRead { [unowned self] in self.foldersJSON }
            manager.onAcceptConfirmed = { [unowned self] in self.scans += 1 }
            vaultManager._testSetAccess(accessible: true, detectedVaults: [], obsidianDirectoryURL: root)
        }

        var share: SyncthingManager.PendingFolderInfo {
            SyncthingManager.PendingFolderInfo(id: folderID, label: "Vault", offeredBy: [])
        }

        /// Where the default path puts the share.
        var target: String { root.appendingPathComponent("Vault", isDirectory: true).path }

        var foldersJSON: String {
            let rows = configured.map {
                "{\"id\":\"\($0.id)\",\"label\":\"Vault\",\"path\":\"\($0.path)\",\"type\":\"sendreceive\",\"paused\":false,\"deviceIDs\":[]}"
            }
            return "[" + rows.joined(separator: ",") + "]"
        }

        var recordedRemoved: Bool { manager.userRemovedFolderIDs.contains(folderID) }

        /// What a confirmed accept clears or writes, set up beforehand: the
        /// vault was removed here, the share was set aside, and a refusal of
        /// it was alerted once.
        func leaveWhatAnAcceptClears() {
            #expect(manager.removeFolder(id: folderID) == nil)
            manager.ignorePendingFolder(id: folderID)
            ShareRefusalAlertStore.markPresented(folderID: folderID, reason: Self.earlierRefusal)
        }

        static let earlierRefusal = "an earlier refusal"

        /// Everything that follows a confirmed accept ran, once (#341): the
        /// removal's record lifted, the path mapping written (#25), the share
        /// no longer set aside, its refusal record cleared (#95), and the
        /// vaults in the selected folder read again.
        func expectWhatAConfirmedAcceptGets(_ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(!recordedRemoved, comment, sourceLocation: sourceLocation)
            #expect(FolderPathReconciler.loadRel()[folderID] == "Vault", comment, sourceLocation: sourceLocation)
            #expect(!manager.ignoredPendingFolderIDs.contains(folderID), comment, sourceLocation: sourceLocation)
            #expect(ShareRefusalAlertStore.shouldPresentAlert(folderID: folderID, reason: Self.earlierRefusal), comment, sourceLocation: sourceLocation)
            #expect(scans == 1, comment, sourceLocation: sourceLocation)
        }

        func tearDown() {
            ShareRefusalAlertStore.clear(folderID: folderID)
            manager.unignorePendingFolder(id: folderID)
            FolderPathReconciler.removeRel(forFolder: folderID)
            ManualShareTargetStore.forgetConsent(forFolder: folderID)
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: sandbox)
        }
    }

    @Test("The note is the bridge's own answer only; a refusal stays a refusal")
    func noteOnlyForTheExportedAnswer() throws {
        let note = try #require(SyncthingManager.acceptNotConfirmedNote(forAnswer: Self.notConfirmed))
        #expect(note == SyncthingManager.acceptNotConfirmedNote)
        #expect(SyncthingManager.acceptNotConfirmedNote(forAnswer: "folder already exists") == nil)
        #expect(SyncthingManager.acceptNotConfirmedNote(forAnswer: "modify config: config commit: timed out after 30s") == nil)
    }

    @Test("The default path: the answer is a waiting accept, nothing a confirmed accept records, and no second accept")
    func defaultPathWaits() throws {
        let rig = try Rig()
        defer { rig.tearDown() }

        let outcome = rig.vaultManager.acceptPendingShare(folder: rig.share, syncthingManager: rig.manager, mergeConfirmed: false)
        #expect(outcome == .notConfirmed(note: SyncthingManager.acceptNotConfirmedNote))
        #expect(rig.manager.acceptsAwaitingConfirmation[rig.folderID].map { SyncthingManager.samePath($0.path, rig.target) } == true)
        #expect(FolderPathReconciler.loadRel()[rig.folderID] == nil)

        // Tapped again while it is still queued: the same note, and nothing
        // reaches the bridge.
        let again = rig.vaultManager.acceptPendingShare(folder: rig.share, syncthingManager: rig.manager, mergeConfirmed: false)
        #expect(again == .notConfirmed(note: SyncthingManager.acceptNotConfirmedNote))
        #expect(rig.acceptsSent == 1)
    }

    @Test("The picker path: the note, no chosen name recorded, and no second accept")
    func pickerPathWaits() throws {
        let rig = try Rig()
        defer { rig.tearDown() }

        let shown = rig.vaultManager.acceptPendingShare(folder: rig.share, intoTargetNamed: "Chosen", syncthingManager: rig.manager)
        #expect(shown == SyncthingManager.acceptNotConfirmedNote)
        #expect(ManualShareTargetStore.target(forFolder: rig.folderID) == nil)
        #expect(FolderPathReconciler.loadRel()[rig.folderID] == nil)
        #expect(rig.manager.acceptsAwaitingConfirmation[rig.folderID] != nil)

        let again = rig.vaultManager.acceptPendingShare(folder: rig.share, intoTargetNamed: "Other", syncthingManager: rig.manager)
        #expect(again == SyncthingManager.acceptNotConfirmedNote)
        #expect(rig.acceptsSent == 1)
    }

    @Test("Seen landed by the poll: the accept is done, and the removal's record is lifted")
    func landingLiftsTheRecord() throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        #expect(rig.manager.removeFolder(id: rig.folderID) == nil)
        #expect(rig.recordedRemoved)

        _ = rig.vaultManager.acceptPendingShare(folder: rig.share, syncthingManager: rig.manager, mergeConfirmed: false)
        // Not confirmed: the record stays, so the automatic pass leaves the
        // share alone meanwhile.
        #expect(rig.recordedRemoved)

        let captured = rig.manager.acceptsAwaitingConfirmation
        rig.configured = [(rig.folderID, rig.target)]
        rig.manager._testApplyPolledFolderRead(json: rig.foldersJSON, readStartedAt: 0, engineRunningAcrossRead: true)
        let settled = rig.manager.settleAcceptsAwaitingConfirmation(stillQueued: [], captured: captured, folderReadApplied: true)
        #expect(settled[rig.folderID] == .landed)
        #expect(rig.manager.acceptsAwaitingConfirmation.isEmpty)
        #expect(!rig.recordedRemoved)
    }

    @Test("Seen refused by the poll: an ordinary pending share again, the removal's record kept")
    func refusalReturnsTheShare() throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        #expect(rig.manager.removeFolder(id: rig.folderID) == nil)
        _ = rig.vaultManager.acceptPendingShare(folder: rig.share, syncthingManager: rig.manager, mergeConfirmed: false)

        // Still queued at the poll's read: nothing changes.
        let captured = rig.manager.acceptsAwaitingConfirmation
        #expect(rig.manager.settleAcceptsAwaitingConfirmation(stillQueued: [rig.folderID], captured: captured, folderReadApplied: true).isEmpty)
        #expect(rig.manager.acceptsAwaitingConfirmation[rig.folderID] != nil)

        // Taken and refused: not configured.
        let settled = rig.manager.settleAcceptsAwaitingConfirmation(stillQueued: [], captured: captured, folderReadApplied: true)
        #expect(settled[rig.folderID] == .gone)
        #expect(rig.manager.acceptsAwaitingConfirmation.isEmpty)
        #expect(rig.recordedRemoved)
    }

    @Test("A tap after the accept landed is that accept having worked, not a refusal")
    func tapAfterTheLandingIsDone() throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        #expect(rig.manager.removeFolder(id: rig.folderID) == nil)
        _ = rig.vaultManager.acceptPendingShare(folder: rig.share, syncthingManager: rig.manager, mergeConfirmed: false)

        // It landed before the poll saw it.
        rig.inFlight = false
        rig.configured = [(rig.folderID, rig.target)]
        let outcome = rig.vaultManager.acceptPendingShare(folder: rig.share, syncthingManager: rig.manager, mergeConfirmed: false)
        #expect(outcome == .accepted)
        #expect(rig.acceptsSent == 1)
        #expect(!rig.recordedRemoved)
        #expect(rig.manager.acceptsAwaitingConfirmation.isEmpty)
    }

    @Test("An accept that lands late gets what an accept answered in time gets: through the poll, through a tap, and in time")
    func aLateLandingGetsWhatAnAcceptInTimeGets() throws {
        // In time: the bridge answers the accept done.
        let inTime = try Rig()
        defer { inTime.tearDown() }
        inTime.leaveWhatAnAcceptClears()
        inTime.answer = nil
        inTime.configured = [(inTime.folderID, inTime.target)]
        #expect(inTime.vaultManager.acceptPendingShare(folder: inTime.share, syncthingManager: inTime.manager, mergeConfirmed: false) == .accepted)
        inTime.expectWhatAConfirmedAcceptGets("answered in time")

        // Late, seen by the poll.
        let byPoll = try Rig()
        defer { byPoll.tearDown() }
        byPoll.leaveWhatAnAcceptClears()
        #expect(byPoll.vaultManager.acceptPendingShare(folder: byPoll.share, syncthingManager: byPoll.manager, mergeConfirmed: false) == .notConfirmed(note: SyncthingManager.acceptNotConfirmedNote))
        #expect(FolderPathReconciler.loadRel()[byPoll.folderID] == nil, "nothing is written while the accept waits")
        #expect(byPoll.scans == 0)
        let captured = byPoll.manager.acceptsAwaitingConfirmation
        byPoll.configured = [(byPoll.folderID, byPoll.target)]
        byPoll.manager._testApplyPolledFolderRead(json: byPoll.foldersJSON, readStartedAt: 0, engineRunningAcrossRead: true)
        #expect(byPoll.manager.settleAcceptsAwaitingConfirmation(stillQueued: [], captured: captured, folderReadApplied: true)[byPoll.folderID] == .landed)
        byPoll.expectWhatAConfirmedAcceptGets("landed, seen by the poll")

        // Late, found by a tap.
        let byTap = try Rig()
        defer { byTap.tearDown() }
        byTap.leaveWhatAnAcceptClears()
        _ = byTap.vaultManager.acceptPendingShare(folder: byTap.share, syncthingManager: byTap.manager, mergeConfirmed: false)
        byTap.inFlight = false
        byTap.configured = [(byTap.folderID, byTap.target)]
        #expect(byTap.vaultManager.acceptPendingShare(folder: byTap.share, syncthingManager: byTap.manager, mergeConfirmed: false) == .accepted)
        byTap.expectWhatAConfirmedAcceptGets("landed, found by a tap")
    }

    @Test("The poll settles only what still holds: not an entry queued again after it read, and not against a folder list it could not apply")
    func onlyWhatStillHoldsIsSettled() throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        #expect(rig.manager.removeFolder(id: rig.folderID) == nil)
        _ = rig.vaultManager.acceptPendingShare(folder: rig.share, syncthingManager: rig.manager, mergeConfirmed: false)
        let olderPass = rig.manager.acceptsAwaitingConfirmation

        // While that pass waits for its reads, a tap settles the accept —
        // taken and refused — and the share is accepted again, to the same
        // folder, and waits again.
        rig.inFlight = false
        #expect(rig.vaultManager.acceptPendingShare(folder: rig.share, syncthingManager: rig.manager, mergeConfirmed: false) == .notConfirmed(note: SyncthingManager.acceptNotConfirmedNote))
        #expect(rig.acceptsSent == 2)
        let requeued = try #require(rig.manager.acceptsAwaitingConfirmation[rig.folderID])
        #expect(requeued != olderPass[rig.folderID], "the accept queued again is another entry, also at the same path")

        // The older pass read the first accept as taken and not configured.
        // The entry waiting now is not the one it read about.
        #expect(rig.manager.settleAcceptsAwaitingConfirmation(stillQueued: [], captured: olderPass, folderReadApplied: true).isEmpty)
        #expect(rig.manager.acceptsAwaitingConfirmation[rig.folderID] == requeued)

        // A pass whose folder list could not be applied decides nothing.
        let thisPass = rig.manager.acceptsAwaitingConfirmation
        #expect(rig.manager.settleAcceptsAwaitingConfirmation(stillQueued: [], captured: thisPass, folderReadApplied: false).isEmpty)
        #expect(rig.manager.acceptsAwaitingConfirmation[rig.folderID] == requeued)
        #expect(rig.recordedRemoved)
    }

    // MARK: - What the person sees

    @MainActor
    private final class Recorder {
        var accepts: [String] = []
    }

    /// Whether the share's accept is still queued, as the coordinator asks
    /// it. A reference, so the test changes what a closure reads after the
    /// closure was made.
    @MainActor
    private final class Queued {
        var value: Bool
        init(_ value: Bool) { self.value = value }
    }

    private static func coordinator(
        pending: [SyncthingManager.PendingFolderInfo],
        awaiting: @escaping @MainActor (String) -> Bool,
        recorder: Recorder,
        outcome: PendingShareAcceptOutcome,
        intoTarget: @escaping @MainActor () -> String? = { nil },
        offersUnreadable: @escaping @MainActor () -> Bool = { false }
    ) -> ShareAcceptCoordinator {
        var environment = ShareAcceptCoordinator.Environment(
            settled: { true },
            vaultAccessible: { true },
            pendingFolders: { pending },
            autoAcceptEligible: { pending },
            accept: { folder, _ in
                recorder.accepts.append(folder.id)
                return outcome
            },
            acceptIntoTarget: { _, _ in intoTarget() },
            ignorePendingFolder: { _ in }
        )
        environment.acceptAwaitingConfirmation = awaiting
        environment.offersUnreadable = offersUnreadable
        return ShareAcceptCoordinator(environment: environment)
    }

    @Test("A tap answered not confirmed gets the note under its own title, and no failure is recorded")
    func tapGetsATitledNote() {
        let recorder = Recorder()
        let share = SyncthingManager.PendingFolderInfo(id: "issue341-tap", label: "Vault", offeredBy: [])
        let c = Self.coordinator(pending: [share], awaiting: { _ in false }, recorder: recorder,
                                 outcome: .notConfirmed(note: SyncthingManager.acceptNotConfirmedNote))
        c.accept(share, source: .manual)
        #expect(c.noteAlert == ShareAcceptNote(title: SyncthingManager.acceptNotConfirmedTitle, message: SyncthingManager.acceptNotConfirmedNote))
        #expect(c.alertMessage == nil)
        #expect(c.pendingShareFailures[share.id] == nil)
    }

    @Test("The automatic pass leaves a share whose accept is queued, and takes it again once the engine refused it")
    func automaticPassWaitsThenResumes() {
        let recorder = Recorder()
        let share = SyncthingManager.PendingFolderInfo(id: "issue341-auto", label: "Vault", offeredBy: [])
        let queued = Queued(true)
        let c = Self.coordinator(pending: [share], awaiting: { _ in queued.value }, recorder: recorder, outcome: .accepted)
        c.runAutomaticPass()
        #expect(recorder.accepts.isEmpty)
        queued.value = false
        c.runAutomaticPass()
        #expect(recorder.accepts == [share.id])
    }

    @Test("The picker closes on a queued accept and the share waits; a refusal stays in the picker")
    func pickerClosesOnAQueuedAccept() {
        let recorder = Recorder()
        let share = SyncthingManager.PendingFolderInfo(id: "issue341-picker", label: "Vault", offeredBy: [])
        let queued = Queued(false)
        let c = Self.coordinator(pending: [share], awaiting: { _ in queued.value }, recorder: recorder, outcome: .accepted,
                                 intoTarget: {
                                     queued.value = true
                                     return SyncthingManager.acceptNotConfirmedNote
                                 })
        #expect(c.acceptManually(folder: share, intoTargetNamed: "Chosen") == nil)
        #expect(c.noteAlert?.title == SyncthingManager.acceptNotConfirmedTitle)

        let refusing = Self.coordinator(pending: [share], awaiting: { _ in false }, recorder: recorder, outcome: .accepted,
                                        intoTarget: { "The folder \"Chosen\" already contains files." })
        #expect(refusing.acceptManually(folder: share, intoTargetNamed: "Chosen") == "The folder \"Chosen\" already contains files.")
        #expect(refusing.noteAlert == nil)
    }

    @Test("The Hub's hand-off shows a queued accept as being added, not as a decision, also once the offer has left the list")
    func hubHandoffShowsAccepting() {
        func status(pending: Set<String>) -> HubShareHandoff {
            HubShareHandoff.status(
                folderID: "vs-a",
                configuredFolderIDs: [],
                pendingFolderIDs: pending,
                autoAcceptEligibleIDs: [],
                recordedFailureIDs: ["vs-a"],
                awaitingConfirmationIDs: ["vs-a"],
                obsidianConnected: true
            )
        }
        #expect(status(pending: ["vs-a"]) == .accepting)
        #expect(status(pending: []) == .accepting, "the offer is gone, the accept is still queued")
    }

    @Test("While the offers cannot be read, a tap on a share whose accept is queued sends nothing and gets the note every tap gets then (#464)")
    func tapWhileTheOffersCannotBeRead() {
        let recorder = Recorder()
        let share = SyncthingManager.PendingFolderInfo(id: "issue341-unreadable-tap", label: "Vault", offeredBy: [])
        let c = Self.coordinator(pending: [share], awaiting: { _ in true }, recorder: recorder, outcome: .accepted,
                                 offersUnreadable: { true })
        c.accept(share, source: .manual)
        #expect(recorder.accepts.isEmpty, "no second accept of a share whose accept is queued")
        #expect(c.alertMessage == SyncthingManager.pendingFoldersUnreadableTapNote)
        #expect(c.noteAlert == nil)
        #expect(c.pendingShareFailures[share.id] == nil)
        #expect(c.acceptManually(folder: share, intoTargetNamed: "Chosen") == SyncthingManager.pendingFoldersUnreadableTapNote)
        #expect(recorder.accepts.isEmpty)
    }

    @Test("While the offers cannot be read, the Hub's hand-off says so rather than that a queued accept is being added; a landed one syncs (#464)")
    func hubHandoffWhileTheOffersCannotBeRead() {
        func status(configured: Set<String> = [], unreadable: Bool) -> HubShareHandoff {
            HubShareHandoff.status(
                folderID: "vs-a",
                configuredFolderIDs: configured,
                pendingFolderIDs: ["vs-a"],
                autoAcceptEligibleIDs: [],
                recordedFailureIDs: [],
                awaitingConfirmationIDs: ["vs-a"],
                obsidianConnected: true,
                offersUnreadable: unreadable
            )
        }
        #expect(status(unreadable: true) == .offersUnreadable)
        #expect(status(unreadable: false) == .accepting)
        #expect(status(configured: ["vs-a"], unreadable: true) == .syncing)
    }

    @Test("A row whose accept is queued offers neither Ignore nor another folder")
    func waitingRowOffersNoWayOut() {
        #expect(!PendingSharesView.offersIgnoreAndChooseVault(awaiting: true))
        #expect(PendingSharesView.offersIgnoreAndChooseVault(awaiting: false))
    }
}

extension EngineBridgeSuites {
    /// The poll's own settling of a waiting accept (#341), with an engine
    /// running — the poll reads nothing without one — and the poll's two
    /// reads that decide it put in place: whether the engine still holds the
    /// accept, and the folder list. Everything else the poll reads is the
    /// engine's.
    @MainActor
    @Suite("The poll settles a waiting accept from its own reads (#341)")
    struct Issue341PollSettlesTests {
        private typealias Rig = Issue341AcceptNotConfirmedTests.Rig

        @Test("The poll reads the queue before the folder list and settles what it read: still queued, landed, refused, and nothing on a list it cannot read")
        func thePollSettlesFromItsOwnReads() async throws {
            TestSupport.resetSyncthingState()
            try #require(SyncBridgeService.startSyncthing(configDir: TestSupport.syncthingConfigPath()) == nil)
            let reads = OSAllocatedUnfairLock(initialState: (inFlight: true, folders: "[]", order: [String]()))
            SyncthingManager._testPollReads.withLock {
                $0 = SyncthingManager.PollReads(
                    acceptInFlight: { _ in reads.withLock { $0.order.append("queue"); return $0.inFlight } },
                    foldersJSON: { reads.withLock { $0.order.append("folders"); return $0.folders } }
                )
            }
            defer {
                SyncthingManager._testPollReads.withLock { $0 = nil }
                TestSupport.resetSyncthingState()
            }

            let rig = try Rig()
            defer { rig.tearDown() }
            rig.leaveWhatAnAcceptClears()
            #expect(rig.vaultManager.acceptPendingShare(folder: rig.share, syncthingManager: rig.manager, mergeConfirmed: false) == .notConfirmed(note: SyncthingManager.acceptNotConfirmedNote))

            // Still queued: the share goes on waiting.
            await rig.manager._testPollOnce()
            #expect(reads.withLock { $0.order } == ["queue", "folders"], "the queue is read before the folder list")
            #expect(rig.manager.acceptsAwaitingConfirmation[rig.folderID] != nil)
            #expect(rig.recordedRemoved)

            // Taken, but the folder list cannot be read: nothing is decided.
            reads.withLock { $0.inFlight = false; $0.folders = "not a folder list" }
            await rig.manager._testPollOnce()
            #expect(rig.manager.acceptsAwaitingConfirmation[rig.folderID] != nil)
            #expect(rig.recordedRemoved)

            // Taken and configured at the accept's path: landed, with all
            // that follows a confirmed accept.
            rig.configured = [(rig.folderID, rig.target)]
            let listed = rig.foldersJSON
            reads.withLock { $0.folders = listed }
            await rig.manager._testPollOnce()
            #expect(rig.manager.acceptsAwaitingConfirmation.isEmpty)
            rig.expectWhatAConfirmedAcceptGets("landed, seen by the poll")

            // Another share's accept, taken and not configured: refused, an
            // ordinary pending share again, its removal's record kept.
            let refused = try Rig()
            defer { refused.tearDown() }
            #expect(refused.manager.removeFolder(id: refused.folderID) == nil)
            _ = refused.vaultManager.acceptPendingShare(folder: refused.share, syncthingManager: refused.manager, mergeConfirmed: false)
            reads.withLock { $0.folders = "[]" }
            await refused.manager._testPollOnce()
            #expect(refused.manager.acceptsAwaitingConfirmation.isEmpty)
            #expect(refused.recordedRemoved)
            #expect(refused.scans == 0)
        }

        @Test("A removal or an Ignore for Now while the poll reads is not undone: the poll does not settle the waiting accept on the list it read before")
        func whatThePersonDidWhileThePollReadsStays() async throws {
            TestSupport.resetSyncthingState()
            try #require(SyncBridgeService.startSyncthing(configDir: TestSupport.syncthingConfigPath()) == nil)
            // The poll's folder read stops until the person has acted, and
            // then answers the list read before: the accept landed.
            let reached = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let listedBefore = OSAllocatedUnfairLock(initialState: "[]")
            SyncthingManager._testPollReads.withLock {
                $0 = SyncthingManager.PollReads(
                    acceptInFlight: { _ in false },
                    foldersJSON: {
                        reached.signal()
                        release.wait()
                        return listedBefore.withLock { $0 }
                    }
                )
            }
            defer {
                SyncthingManager._testPollReads.withLock { $0 = nil }
                TestSupport.resetSyncthingState()
            }

            for removes in [true, false] {
                let rig = try Rig()
                defer { rig.tearDown() }
                #expect(rig.vaultManager.acceptPendingShare(folder: rig.share, syncthingManager: rig.manager, mergeConfirmed: false) == .notConfirmed(note: SyncthingManager.acceptNotConfirmedNote))
                rig.configured = [(rig.folderID, rig.target)]
                let listed = rig.foldersJSON
                listedBefore.withLock { $0 = listed }

                let poll = Task { await rig.manager._testPollOnce() }
                let pollRead = await withCheckedContinuation { (read: CheckedContinuation<Bool, Never>) in
                    DispatchQueue.global().async {
                        read.resume(returning: reached.wait(timeout: .now() + 30) == .success)
                    }
                }
                guard pollRead else {
                    // An engine that stopped before the poll's check: the
                    // poll returns without reading, and the test fails
                    // instead of waiting for good.
                    Issue.record("the poll did not read the folder list within 30 seconds")
                    release.signal()
                    await poll.value
                    return
                }
                if removes {
                    // The engine removes the vault; the removal's own read
                    // finds it gone.
                    rig.configured = []
                    #expect(rig.manager.removeFolder(id: rig.folderID) == nil)
                } else {
                    rig.manager.ignorePendingFolder(id: rig.folderID)
                }
                release.signal()
                await poll.value

                // Nothing that follows a confirmed accept ran: it lifts the
                // removal's record and the mark of a share set aside. (The
                // engine here offers nothing, so the poll's list of offers
                // drops the mark either way; the steps that did not run are
                // the check for it.)
                let what: Comment = removes ? "removed while the poll read" : "set aside while the poll read"
                #expect(rig.manager.acceptsAwaitingConfirmation[rig.folderID] == nil, what)
                #expect(rig.scans == 0, what)
                #expect(FolderPathReconciler.loadRel()[rig.folderID] == nil, what)
                if removes {
                    #expect(rig.recordedRemoved, what)
                }
            }
        }
    }
}
