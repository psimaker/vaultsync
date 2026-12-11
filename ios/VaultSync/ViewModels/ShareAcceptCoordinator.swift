import Foundation
import Observation

/// The pending-share accept pass, extracted from ContentView so it is no
/// longer tied to one mount point (issue #92): ContentView owned the only
/// accept triggers, so a share offered while onboarding was on screen sat
/// invisible until the user left onboarding — while setup step 3 promised
/// automatic acceptance. OnboardingView and ContentView now drive this one
/// coordinator with the IDENTICAL gates:
///
/// - settled paths (#56, decision 008),
/// - Obsidian access (`vaultAccessible`),
/// - the auto-accept eligibility list (ignored and user-removed shares stay
///   manual — doctrine 002 / #52),
/// - the merge-consent handshake (#54, decision 007): the automatic pass only
///   parks a needs-merge share; the dialog is a manual-accept affair.
///
/// All effects are injected (`Environment`) so every gate and outcome is
/// unit-testable without SwiftUI, the filesystem, or the bridge —
/// `ShareAcceptCoordinatorTests` (#92); house pattern: PathCollisionGuard.
@MainActor
@Observable
final class ShareAcceptCoordinator {

    // MARK: - Types

    /// A share whose label-default target already contains files, waiting for
    /// the user's explicit merge decision (#54). Drives the merge confirmation
    /// dialog; confirming re-runs the accept with `path` as the confirmed
    /// path, which re-validates everything at confirm time. Only manual accepts
    /// set it — the automatic pass records the parked state and waits (decision 007).
    struct MergeConfirmationRequest: Identifiable {
        let folder: SyncthingManager.PendingFolderInfo
        /// The folder the question names, as the accept computed it (#552).
        let path: String
        let targetName: String
        /// The selected folder still holds a vault's earlier copy, so the
        /// target is most likely part of it: the question says not to
        /// combine (#308).
        var targetInEarlierCopy: Bool = false
        var id: String { folder.id }
    }

    enum AcceptSource {
        case automatic
        case manual
    }

    /// Injected effects — `live` binds them to the managers.
    struct Environment {
        var settled: @MainActor () -> Bool
        var vaultAccessible: @MainActor () -> Bool
        var pendingFolders: @MainActor () -> [SyncthingManager.PendingFolderInfo]
        var autoAcceptEligible: @MainActor () -> [SyncthingManager.PendingFolderInfo]
        var accept: @MainActor (_ folder: SyncthingManager.PendingFolderInfo, _ confirmedPath: String?) -> PendingShareAcceptOutcome
        var acceptIntoTarget: @MainActor (_ folder: SyncthingManager.PendingFolderInfo, _ targetName: String) -> String?
        var ignorePendingFolder: @MainActor (_ id: String) -> Void
        // Once-per-reason gating of the automatic-refusal modal (#95); the
        // inline share row keeps every failure visible regardless. Defaults
        // keep the modal ungated so focused tests need not wire the store.
        var shouldPresentRefusalAlert: @MainActor (_ folderID: String, _ reason: String) -> Bool = { _, _ in true }
        var markRefusalAlertPresented: @MainActor (_ folderID: String, _ reason: String) -> Void = { _, _ in }
        /// The selected folder is one Obsidian lists no vault from, and the
        /// user has not chosen to keep it (#270, decision 060).
        var selectedFolderHidesVaults: @MainActor () -> Bool = { false }
        /// The selected folder still holds a vault's earlier copy
        /// (`ObsidianVisibility.holdsEarlierCopy`, #308).
        var selectedFolderHoldsEarlierCopy: @MainActor () -> Bool = { false }
        /// An accept of the share was handed to the engine and is not
        /// confirmed yet (#341): the share waits for it, and nothing accepts
        /// it a second time.
        var acceptAwaitingConfirmation: @MainActor (_ folderID: String) -> Bool = { _ in false }
        /// The offers could not be read (#464): the rows shown are the last
        /// ones read, and nothing is accepted from them until a list is read.
        var offersUnreadable: @MainActor () -> Bool = { false }

        static func live(
            syncthingManager: SyncthingManager,
            vaultManager: VaultManager
        ) -> Environment {
            Environment(
                settled: { syncthingManager.pathSettlement.settled },
                vaultAccessible: { vaultManager.isAccessible },
                pendingFolders: { syncthingManager.pendingFolders },
                autoAcceptEligible: { syncthingManager.autoAcceptEligiblePendingFolders },
                accept: { folder, confirmedPath in
                    vaultManager.acceptPendingShare(
                        folder: folder,
                        syncthingManager: syncthingManager,
                        confirmedPath: confirmedPath
                    )
                },
                acceptIntoTarget: { folder, targetName in
                    vaultManager.acceptPendingShare(
                        folder: folder,
                        intoTargetNamed: targetName,
                        syncthingManager: syncthingManager
                    )
                },
                ignorePendingFolder: { syncthingManager.ignorePendingFolder(id: $0) },
                shouldPresentRefusalAlert: { ShareRefusalAlertStore.shouldPresentAlert(folderID: $0, reason: $1) },
                markRefusalAlertPresented: { ShareRefusalAlertStore.markPresented(folderID: $0, reason: $1) },
                selectedFolderHidesVaults: { syncthingManager.selectedFolderHidesVaultsFromObsidian },
                selectedFolderHoldsEarlierCopy: {
                    ObsidianVisibility.selectedFolderHoldsEarlierCopy(vaultManager.obsidianBasePath)
                },
                acceptAwaitingConfirmation: { syncthingManager.acceptsAwaitingConfirmation[$0] != nil },
                offersUnreadable: { syncthingManager.pendingFoldersUnreadable }
            )
        }
    }

    // MARK: - Published state

    private(set) var pendingShareFailures: [String: SyncUserError] = [:]
    /// Shares the automatic pass parked only because the selected folder is
    /// one Obsidian lists no vault from (#270). When that stops being true —
    /// another folder was selected, or the user keeps this one — they are
    /// released; a failure recorded for any other reason is not touched.
    private var parkedForPlace: Set<String> = []
    private(set) var pendingShareInFlight: Set<String> = []

    /// Set only by manual accepts; the home screen binds its merge dialog to
    /// it. Writable so the host's Cancel button (and the UI-audit fixture)
    /// can clear/seed it.
    var pendingMergeConfirmation: MergeConfirmationRequest?

    /// One-shot message for whichever host view is mounted: it presents the
    /// text in its own alert and resets this to nil.
    var alertMessage: String?

    /// One-shot note — no failure — for whichever host view is mounted: it
    /// presents it under its own title and resets this to nil (#341).
    var noteAlert: ShareAcceptNote?

    private let environment: Environment

    init(environment: Environment) {
        self.environment = environment
    }

    // MARK: - Automatic pass

    func runAutomaticPass() {
        let pendingIDs = Set(environment.pendingFolders().map(\.id))
        pendingShareFailures = pendingShareFailures.filter { pendingIDs.contains($0.key) }
        pendingShareInFlight = pendingShareInFlight.intersection(pendingIDs)
        parkedForPlace = parkedForPlace.intersection(pendingIDs)

        // Accept decisions only run on settled paths (#56, decision 008): a
        // pass during a pending path reconcile would judge overlap against
        // pre-reconcile folder paths — stale exactly after a container move.
        // Held passes re-fire from the hosts' settled onChange triggers.
        guard environment.settled() else { return }

        // Not from rows the last read left (#464): the bridge would read the
        // offers again and refuse each, and every refusal would put a failure
        // card beside the notice that the list could not be read. The hosts
        // run the pass again once a list is read.
        guard !environment.offersUnreadable() else { return }

        guard environment.vaultAccessible() else { return }

        // No share goes into a folder Obsidian lists no vault from without
        // the user's tap (#270): accepted automatically it would arrive in
        // full, count up, and never appear in Obsidian — the report itself.
        // It is a decision waiting for the user, not an error: the row says
        // what to do, no alert. An explicit accept still goes through.
        if environment.selectedFolderHidesVaults() {
            for folder in environment.autoAcceptEligible() where pendingShareFailures[folder.id] == nil
                && !environment.acceptAwaitingConfirmation(folder.id) {
                pendingShareFailures[folder.id] = SyncUserError(
                    category: .fileAccess,
                    title: L10n.tr("Obsidian Would Not Show This Vault"),
                    message: L10n.tr("The folder VaultSync is connected to is not Obsidian's own folder, so this vault would arrive where Obsidian does not list it."),
                    remediation: L10n.tr("Follow the notice under Sync Issues to select Obsidian's folder first. To sync it here anyway, tap \"Review and Accept\"."),
                    technicalDetails: nil
                )
                parkedForPlace.insert(folder.id)
            }
            return
        }
        for id in parkedForPlace {
            pendingShareFailures.removeValue(forKey: id)
        }
        parkedForPlace.removeAll()

        // Auto-accept skips shares whose folder the user removed on this
        // iPhone (doctrine 002 / #52) — those stay visible as pending rows
        // until the user accepts them explicitly.
        // Nor a share whose accept is queued in the engine (#341): it waits
        // for that accept, and once the engine has refused it the share is
        // an ordinary pending one again and the pass may take it.
        for folder in environment.autoAcceptEligible() where pendingShareFailures[folder.id] == nil {
            guard !pendingShareInFlight.contains(folder.id),
                  !environment.acceptAwaitingConfirmation(folder.id) else { continue }
            accept(folder, source: .automatic)
        }
    }

    // MARK: - Accepts

    func accept(
        _ folder: SyncthingManager.PendingFolderInfo,
        source: AcceptSource,
        confirmedPath: String? = nil
    ) {
        // Accept decisions only run on settled paths (#56, decision 008). The
        // automatic pass is already held in runAutomaticPass and re-fires on
        // settle; this guard also covers the manual paths (retry, merge
        // confirmation — #54's re-validation would otherwise judge the same
        // stale occupied set). A manual tap gets the transient explanation,
        // never a silent no-op (002). No failure is recorded, so nothing
        // blocks the automatic re-fire.
        guard environment.settled() else {
            if source == .manual {
                alertMessage = L10n.tr("Vault locations are still being checked. Try again in a moment.")
            }
            return
        }
        // Nothing is accepted from rows the last read left while the offers
        // cannot be read (#464); a tap is told to try again, no failure is
        // recorded.
        guard !environment.offersUnreadable() else {
            if source == .manual {
                alertMessage = SyncthingManager.pendingFoldersUnreadableTapNote
            }
            return
        }

        // Whatever this attempt records is its own outcome, not the parking.
        parkedForPlace.remove(folder.id)
        pendingShareInFlight.insert(folder.id)
        let outcome = environment.accept(folder, confirmedPath)
        pendingShareInFlight.remove(folder.id)

        switch outcome {
        case .refused(let err):
            // The refusal is written for the user — why, and the way out —
            // and is shown as it is (#270): the engine-error mapper matched
            // none of it and replaced it with "unexpected error".
            let userError = SyncUserError.guidance(err, title: L10n.tr("Could Not Accept Share"))
            pendingShareFailures[folder.id] = userError
            // The automatic pass re-runs on every launch (initial: true), so a
            // persistently refused share re-fired the same modal forever (#95).
            // The modal is once per (folder, reason), persisted; the inline
            // share row keeps the failure visible every session regardless.
            // alertMessage == nil: with two refusals in one synchronous pass
            // the second would overwrite the first's one-shot message while
            // both got marked as presented — the first alert would be
            // suppressed forever without ever rendering. First refusal wins
            // the slot; later ones stay unmarked and alert on a later pass.
            if source == .automatic,
               alertMessage == nil,
               environment.shouldPresentRefusalAlert(folder.id, err) {
                environment.markRefusalAlertPresented(folder.id, err)
                alertMessage = L10n.fmt(
                    "Could not accept share '%@'.\n\n%@",
                    folder.label.isEmpty ? folder.id : folder.label,
                    userError.userVisibleDescription
                )
            }

        case .needsMergeConfirmation(let path, let targetName):
            // The target already holds content — never merge without the
            // user's explicit decision (#54, doctrine 002/006). The share row
            // keeps the explanation either way (also stops auto retries); an
            // explicit tap additionally gets the confirmation dialog. No
            // modal alert on the automatic pass: this is a decision waiting
            // for the user, not an error.
            let inEarlierCopy = environment.selectedFolderHoldsEarlierCopy()
            pendingShareFailures[folder.id] = Self.folderHoldsFiles(targetName, inEarlierCopy: inEarlierCopy)
            if source == .manual {
                pendingMergeConfirmation = MergeConfirmationRequest(
                    folder: folder,
                    path: path,
                    targetName: targetName,
                    targetInEarlierCopy: inEarlierCopy
                )
            }

        case .placementChanged(let targetName, let holdsFiles):
            // The yes was for another folder than the one the share would
            // go to now (#552): no second question follows it. The failure
            // parks the share, so the automatic pass leaves it alone.
            pendingShareFailures[folder.id] = holdsFiles
                ? Self.folderHoldsFiles(targetName, inEarlierCopy: environment.selectedFolderHoldsEarlierCopy())
                : SyncUserError(
                    category: .fileAccess,
                    title: L10n.tr("Nothing Was Combined"),
                    message: L10n.fmt("This vault would now sync into the folder “%@”.", targetName),
                    remediation: L10n.tr("Tap \"Review and Accept\" to decide, or \"Choose Vault…\" to pick a different location."),
                    technicalDetails: nil
                )
            if source == .manual {
                noteAlert = ShareAcceptNote(
                    title: L10n.tr("Nothing Was Combined"),
                    message: L10n.tr("The folder this vault would sync into changed while the question was open, so VaultSync did not accept the share. Its row under Pending Shares names the folder it would sync into now.")
                )
            }

        case .notConfirmed(let note):
            // The accept is queued in the engine and may still land (#341).
            // It is no failure: the share waits for it — the row, the Hub's
            // hand-off and onboarding read that from the manager, which also
            // keeps the automatic pass away — and a tap gets the note under
            // its own title.
            pendingShareFailures.removeValue(forKey: folder.id)
            if source == .manual {
                noteAlert = ShareAcceptNote(title: SyncthingManager.acceptNotConfirmedTitle, message: note)
            }

        case .accepted:
            // A future refusal after a successful accept is a new situation —
            // it may alert again (#95) — and the share is no longer set
            // aside: the manager clears both with the rest of what follows a
            // confirmed accept, also for one that lands late (#341).
            pendingShareFailures.removeValue(forKey: folder.id)
        }
    }

    /// Accept a share into a user-picked target (#52). Returns the error to
    /// show inline in the picker sheet, or nil on success (the sheet then
    /// dismisses itself).
    func acceptManually(
        folder: SyncthingManager.PendingFolderInfo,
        intoTargetNamed targetName: String
    ) -> String? {
        // Accept decisions only run on settled paths (#56, decision 008) —
        // the picker's empty-target and overlap validation (#52) reads the
        // same occupied-path set the reconcile is still rewriting.
        guard environment.settled() else {
            return L10n.tr("Vault locations are still being checked. Try again in a moment.")
        }
        guard !environment.offersUnreadable() else {
            return SyncthingManager.pendingFoldersUnreadableTapNote
        }

        pendingShareInFlight.insert(folder.id)
        let err = environment.acceptIntoTarget(folder, targetName)
        pendingShareInFlight.remove(folder.id)

        if err != nil, environment.acceptAwaitingConfirmation(folder.id) {
            // Queued in the engine, not refused (#341): the picker closes and
            // the share waits for the accept, as after any other tap.
            pendingShareFailures.removeValue(forKey: folder.id)
            noteAlert = ShareAcceptNote(title: SyncthingManager.acceptNotConfirmedTitle, message: SyncthingManager.acceptNotConfirmedNote)
            return nil
        }
        if let err {
            // Written for the user, shown as it is (#270).
            return err
        }
        // The refusal record and the set-aside mark are cleared by the
        // manager with the rest of what follows a confirmed accept (#341).
        pendingShareFailures.removeValue(forKey: folder.id)
        return nil
    }

    /// The user confirmed merging the share into the existing folder — re-run
    /// the accept with consent for the folder the question named. Everything
    /// (overlaps, emptiness, the resolved path) is re-validated at confirm
    /// time; a share now placed in another folder is not accepted (#552).
    func confirmMergeAccept(_ request: MergeConfirmationRequest) {
        pendingMergeConfirmation = nil
        pendingShareFailures.removeValue(forKey: request.folder.id)
        accept(request.folder, source: .manual, confirmedPath: request.path)
    }

    func retry(_ folder: SyncthingManager.PendingFolderInfo) {
        pendingShareFailures.removeValue(forKey: folder.id)
        accept(folder, source: .manual)
    }

    func ignore(_ folder: SyncthingManager.PendingFolderInfo) {
        environment.ignorePendingFolder(folder.id)
        pendingShareFailures.removeValue(forKey: folder.id)
        parkedForPlace.remove(folder.id)
    }

    /// The row of a share whose target holds files. A target in an earlier
    /// copy keeps the warning the row showed before the tap (#306): the row
    /// and the question say the same (#308).
    private static func folderHoldsFiles(_ targetName: String, inEarlierCopy: Bool) -> SyncUserError {
        SyncUserError(
            category: .fileAccess,
            title: L10n.tr("Folder Already Contains Files"),
            message: inEarlierCopy
                ? L10n.fmt(
                    "The folder “%@” already holds files. If they belong to the copy that arrived earlier, do not combine them: tap \"Choose Vault…\" and give this vault another folder name.",
                    targetName
                )
                : L10n.fmt(
                    "The folder \"%@\" already contains files. Accepting this share would combine its contents with the shared vault and sync the result to the other devices.",
                    targetName
                ),
            // The message carries the way out; "Review and Accept to
            // decide" would offer the merge it advises against (066).
            remediation: inEarlierCopy
                ? ""
                : L10n.tr("Tap \"Review and Accept\" to decide, or \"Choose Vault…\" to pick a different location."),
            technicalDetails: nil
        )
    }

    /// A share that had no safe location under the old Obsidian root may
    /// succeed under a newly connected one (#45 follow-up) — clear recorded
    /// failures so the next pass attempts it again.
    func clearRecordedFailures() {
        pendingShareFailures.removeAll()
        parkedForPlace.removeAll()
    }
}

/// A note the coordinator hands its host: not a failure, so the host shows
/// it under its own title instead of the failure alert's (#341).
struct ShareAcceptNote: Equatable, Sendable {
    let title: String
    let message: String
}
