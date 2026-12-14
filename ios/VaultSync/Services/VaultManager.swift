import Foundation
import Observation
import os

private let logger = Logger(subsystem: "eu.vaultsync.app", category: "vaults")

/// Manages access to the Obsidian directory on iOS.
///
/// On iOS, Obsidian stores all vaults in a fixed location visible as
/// "On My iPhone/Obsidian/" in the Files app. VaultManager holds a single
/// security-scoped bookmark to this directory and auto-discovers vaults within it.
@Observable @MainActor
final class VaultManager {

    /// URL of the Obsidian root directory (nil if no access granted yet).
    private(set) var obsidianDirectoryURL: URL?

    /// Whether the Obsidian directory is currently accessible.
    private(set) var isAccessible = false

    /// Vault names discovered in the Obsidian directory (subdirectories containing `.obsidian/`).
    private(set) var detectedVaults: [String] = []
    private(set) var accessIssue: SyncUserError?
    private(set) var needsReconnect = false

    /// One-time, non-blocking notice set when the user picks a folder that is
    /// itself a vault. A vault that already syncs into it keeps syncing, but
    /// no share is accepted there: it has no folder of its own to go to (the
    /// #45 follow-up nesting trap, #270) — point at the container up front
    /// instead of failing at accept time. The UI presents and then clears it.
    private(set) var selectionAdvisory: String?

    func clearSelectionAdvisory() {
        selectionAdvisory = nil
    }

    private static let obsidianBookmarkID = "obsidian-root"

    /// Lease ownership is separate from UI accessibility. A visible Boolean
    /// cannot prove which successful start a later stop is allowed to consume.
    @ObservationIgnored private var foregroundLease: SecurityScopedLease?

    /// External effects used by the foreground access path. Production uses
    /// the real bookmark/filesystem APIs; tests inject deterministic counters
    /// and failures so lease ownership can be proven without a file provider.
    struct Environment {
        var acquireAccess: @MainActor (URL, SecurityScopedLeaseOwner) -> SecurityScopedLease?
        var sameResource: @MainActor (URL, URL) -> Bool
        var validateDirectory: @MainActor (URL, FolderSelectionMode) -> String?
        /// Whether a vault already syncs on this install, read without the
        /// engine (which may not be up when the folder is granted).
        var hasSyncedFolders: @MainActor () -> Bool
        var makeBookmarkData: @MainActor (URL) throws -> Data
        var persistBookmarkData: @MainActor (Data) -> Void
        var refreshBookmarkData: @MainActor (Data, Data) -> Bool
        var resolveBookmark: @MainActor () -> BookmarkService.ResolvedBookmark?
        var hasBookmark: @MainActor () -> Bool
        var scanVaults: @MainActor (URL) -> [String]?
        var cleanupLegacyBookmarks: @MainActor () -> Void
        /// Which other vaults sync in the selected folder (#310, decision
        /// 060), asked by the grant before it takes a folder other than the
        /// selected one. The argument is the selected folder's path, nil
        /// when none is selected or it cannot be read.
        var selectedFolderVaults: @MainActor (String?) -> SyncthingManager.SelectedFolderVaults

        /// The environment the app runs with: the rule asked of the manager
        /// that runs the engine. `VaultSyncApp` builds its `VaultManager`
        /// with this one.
        @MainActor
        static func live(syncthingManager: SyncthingManager) -> Self {
            var environment = live
            environment.selectedFolderVaults = { syncthingManager.vaultsSyncingInSelectedFolder(selectedRoot: $0) }
            return environment
        }

        /// Without a manager that runs the engine the rule answers as for an
        /// engine that is not running: nothing selected, nothing is cut off;
        /// a selected folder, and nothing can be told.
        @MainActor
        static var live: Self {
            Self(
                acquireAccess: { url, owner in
                    BookmarkService.acquireAccess(to: url, owner: owner)
                },
                // Conservative equality: a false negative only performs a
                // balanced handoff, while a false positive could reuse access
                // for a different provider resource.
                sameResource: { $0.standardizedFileURL == $1.standardizedFileURL },
                validateDirectory: { VaultManager.liveValidationError(for: $0, mode: $1) },
                // The reconciler records where every configured folder lives
                // and drops the record when the folder is removed.
                hasSyncedFolders: { !FolderPathReconciler.loadRel().isEmpty },
                makeBookmarkData: { try BookmarkService.makeBookmarkData(for: $0) },
                persistBookmarkData: {
                    BookmarkService.persistBookmarkData(
                        $0,
                        identifier: VaultManager.obsidianBookmarkID
                    )
                },
                refreshBookmarkData: { data, sourceData in
                    BookmarkService.refreshBookmarkData(
                        data,
                        replacing: sourceData,
                        identifier: VaultManager.obsidianBookmarkID
                    )
                },
                resolveBookmark: {
                    BookmarkService.resolveBookmark(identifier: VaultManager.obsidianBookmarkID)
                },
                hasBookmark: {
                    BookmarkService.hasBookmark(identifier: VaultManager.obsidianBookmarkID)
                },
                scanVaults: { VaultManager.vaultSubfolderNames(in: $0) },
                cleanupLegacyBookmarks: {
                    let legacyIDs = BookmarkService.allBookmarkIdentifiers()
                        .filter { $0.hasPrefix("vault-") }
                    for id in legacyIDs {
                        BookmarkService.deleteBookmark(identifier: id)
                        logger.info("Cleaned up legacy bookmark")
                    }
                },
                selectedFolderVaults: { root in
                    SyncthingManager.vaultsSyncing(
                        inSelectedFolder: root,
                        engineRunning: false,
                        pathsSettled: false,
                        folderListPending: false,
                        folders: []
                    )
                }
            )
        }
    }

    private let environment: Environment

    init(environment: Environment = .live) {
        self.environment = environment
    }

    // MARK: - Access Grant (one-time, from onboarding)

    /// Grant access to the Obsidian root directory via a user-picked URL.
    /// Returns nil on success, error message on failure.
    ///
    /// While nothing syncs yet, the folder has to be one Obsidian shows
    /// vaults from (`FolderSelectionMode.firstSelection`, #270). Once a vault
    /// syncs — `engineHasFolders`, or the reconciler's record when the engine
    /// is not up — the rule those vaults were set up under keeps applying, so
    /// the folder they live in can be granted again after its permission was
    /// lost or the device was restored.
    func grantAccess(url: URL, engineHasFolders: Bool = false) -> String? {
        if let refusal = anotherFolderRefusal(for: url) {
            return refusal
        }
        let priorLease = foregroundLease
        let reusesPriorLease = priorLease.map {
            $0.isActive && environment.sameResource($0.url, url)
        } ?? false

        var candidateLease: SecurityScopedLease?
        if !reusesPriorLease {
            guard let acquired = environment.acquireAccess(url, .foreground) else {
                return L10n.tr("Could not access the selected folder.")
            }
            candidateLease = acquired
        }
        // Only a newly acquired, not-yet-adopted candidate is released on
        // failure. Same-URL validation reuses the existing foreground lease.
        defer { candidateLease?.release() }

        let mode: FolderSelectionMode = engineHasFolders || environment.hasSyncedFolders()
            ? .existingInstall
            : .firstSelection
        if let validationError = environment.validateDirectory(url, mode) {
            return validationError
        }

        guard let names = environment.scanVaults(url) else {
            return L10n.tr("VaultSync can no longer read your Obsidian directory. Reconnect the folder to restore sync access.")
        }

        let advisory = preparedSelectionAdvisory(for: url, detectedVaults: names)

        let bookmarkData: Data
        do {
            bookmarkData = try environment.makeBookmarkData(url)
        } catch {
            return L10n.fmt("Failed to save access permission: %@", error.localizedDescription)
        }

        environment.persistBookmarkData(bookmarkData)
        // No fallible step may occur between the bookmark commit and this
        // synchronous MainActor commit. The old lease stays active until all
        // candidate proof has succeeded and the new state is adopted.
        if let acquired = candidateLease {
            foregroundLease = acquired
            candidateLease = nil
        }
        obsidianDirectoryURL = url
        isAccessible = true
        needsReconnect = false
        accessIssue = nil
        detectedVaults = names
        selectionAdvisory = advisory.message

        if !reusesPriorLease {
            priorLease?.release()
        }
        cleanupLegacyBookmarks()

        logger.info("Obsidian directory access granted (selectedFolderIsVault=\(advisory.pickedFolderIsVault))")
        return nil
    }

    /// Every folder picker ends in `grantAccess`, and the grant asks here
    /// before it touches anything: a folder other than the selected one is
    /// taken only while no other vault syncs in the selected one (#310,
    /// decision 060). A new selection replaces the one grant those vaults
    /// are read through and cuts them off from the folder they live in. The
    /// selected folder itself is always taken again — that renews the
    /// grant and cuts nothing off — and so is any folder while none is
    /// selected or the selected one cannot be read.
    private func anotherFolderRefusal(for url: URL) -> String? {
        let selected = isAccessible ? obsidianDirectoryURL : nil
        if let selected, Self.isSameFolder(selected, url, sameResource: environment.sameResource) {
            return nil
        }
        switch environment.selectedFolderVaults(selected?.path) {
        case .known(let vaults) where vaults.isEmpty:
            return nil
        case .known:
            logger.info("Refused another folder while vaults are set up in the selected one")
            return L10n.tr("Vaults are still set up in the folder VaultSync is connected to, and selecting another folder would cut them off from it. VaultSync keeps the current folder. You can select the same folder again; to use another one, remove the vaults that are set up in the current folder first.")
        case .unknown:
            // Not only while VaultSync starts: also while a path reconcile
            // runs, as on a return to the app.
            logger.info("Refused another folder while it cannot be told which vaults are set up in the selected one")
            return L10n.tr("VaultSync cannot tell yet which vaults are set up in the folder it is connected to, so it keeps that folder for now. You can select the same folder again; to select another one, try again in a moment.")
        }
    }

    /// The folder picker hands out a path the stored selection may spell
    /// otherwise (`/var` and `/private/var`); the data volume is
    /// case-folding.
    static func isSameFolder(
        _ selected: URL,
        _ picked: URL,
        sameResource: @MainActor (URL, URL) -> Bool
    ) -> Bool {
        sameResource(selected, picked)
            || FolderPathReconciler.canonical(selected.path).lowercased()
                == FolderPathReconciler.canonical(picked.path).lowercased()
    }

    // MARK: - Restore on Launch

    /// Restore access from saved bookmark. Safe to call multiple times: the
    /// owned token, not a UI Boolean, is the no-double-start guard.
    func restoreAccess() {
        if foregroundLease?.isActive == true { return }
        foregroundLease = nil

        guard let resolvedBookmark = environment.resolveBookmark() else {
            if environment.hasBookmark() {
                markReconnectRequired(
                    reason: L10n.tr("VaultSync can no longer resolve the saved Obsidian folder permission. Reconnect the Obsidian directory to continue syncing.")
                )
                logger.warning("Obsidian bookmark exists but could not be resolved")
            } else {
                logger.info("No Obsidian directory bookmark found")
            }
            return
        }
        let url = resolvedBookmark.url

        guard let acquiredLease = environment.acquireAccess(url, .foreground) else {
            markReconnectRequired(
                reason: L10n.tr("VaultSync cannot access the saved Obsidian folder anymore. Reconnect the Obsidian directory to continue syncing.")
            )
            logger.warning("Cannot access Obsidian directory")
            return
        }
        var candidateLease: SecurityScopedLease? = acquiredLease
        defer { candidateLease?.release() }

        // A folder that was granted before stays granted under the rule it was
        // granted by: nothing here may cut a syncing vault off (#270).
        if let validationError = environment.validateDirectory(url, .existingInstall) {
            markReconnectRequired(reason: validationError)
            logger.warning("Saved Obsidian directory failed validation")
            return
        }

        guard let names = environment.scanVaults(url) else {
            markReconnectRequired(
                reason: L10n.tr("VaultSync can no longer read your Obsidian directory. Reconnect the folder to restore sync access.")
            )
            logger.warning("Saved Obsidian directory scan failed")
            return
        }

        if resolvedBookmark.isStale {
            let bookmarkData: Data
            do {
                bookmarkData = try environment.makeBookmarkData(url)
            } catch {
                logger.warning("Could not refresh stale Obsidian bookmark")
                markReconnectRequired(
                    reason: L10n.fmt("Failed to save access permission: %@", error.localizedDescription)
                )
                return
            }
            guard environment.refreshBookmarkData(
                bookmarkData,
                resolvedBookmark.sourceData
            ) else {
                markReconnectRequired(
                    reason: L10n.tr("VaultSync can no longer resolve the saved Obsidian folder permission. Reconnect the Obsidian directory to continue syncing.")
                )
                logger.warning("Skipped stale Obsidian bookmark refresh after a concurrent permission change")
                return
            }
            logger.info("Refreshed stale Obsidian bookmark")
        }

        foregroundLease = candidateLease
        candidateLease = nil
        obsidianDirectoryURL = url
        isAccessible = true
        needsReconnect = false
        accessIssue = nil
        detectedVaults = names
        selectionAdvisory = nil

        logger.info("Obsidian directory access restored")
    }

    // MARK: - Vault Discovery

    /// Scan the Obsidian directory for vault subdirectories (those containing `.obsidian/`).
    func scanForVaults() {
        guard let url = obsidianDirectoryURL else {
            detectedVaults = []
            return
        }

        guard let names = environment.scanVaults(url) else {
            // This wrapper is the foreground owner. The scan primitive itself
            // is read-only and never releases a lease it did not acquire.
            releaseForegroundLease()
            markReconnectRequired(
                reason: L10n.tr("VaultSync can no longer read your Obsidian directory. Reconnect the folder to restore sync access.")
            )
            return
        }

        detectedVaults = names

        logger.info("Detected \(self.detectedVaults.count) vault(s) in Obsidian directory")
    }

    /// Names of the direct subdirectories of `url` that hold a `.obsidian/`
    /// config — the vaults living inside it. Returns nil when the directory
    /// cannot be read at all (revoked access), as opposed to
    /// readable-but-empty (`[]`) — callers treat the two differently.
    nonisolated static func vaultSubfolderNames(in url: URL) -> [String]? {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        return contents.compactMap { itemURL in
            var isDir: ObjCBool = false
            let obsidianDir = itemURL.appendingPathComponent(".obsidian", isDirectory: true)
            if fm.fileExists(atPath: obsidianDir.path, isDirectory: &isDir), isDir.boolValue {
                return itemURL.lastPathComponent
            }
            return nil
        }.sorted()
    }

    /// Whether the connected root is itself a single vault — as opposed to a
    /// container holding vaults one level down. A bare `.obsidian/` at the
    /// top level is NOT sufficient: the legacy whole-root sync can leave a
    /// stray vault config in the container (the offering peer's `.obsidian`
    /// synced straight into the root), and Obsidian never nests vaults in
    /// normal use — so the presence of any vault subfolder wins and the root
    /// stays a pure container (decision 014). Misclassifying here is what
    /// collapses a share into the container root, nesting every existing
    /// vault inside that share's synced tree (the #45 family).
    ///
    /// An app's own folder (`isAppDocumentsRoot`) is a container whatever it
    /// holds: Obsidian lists that folder's direct subfolders as vaults and
    /// never the folder itself, so a `.obsidian/` left in it — with every
    /// vault gone — still does not make it one (#270).
    nonisolated static func rootIsItselfVault(
        isAppDocumentsRoot: Bool,
        hasOwnConfig: Bool,
        hasVaultSubfolders: Bool
    ) -> Bool {
        !isAppDocumentsRoot && hasOwnConfig && !hasVaultSubfolders
    }

    /// `rootIsItselfVault` for the selected folder as it is on disk right now.
    /// A fresh read, not the cached `detectedVaults`: every caller decides a
    /// sync target with it.
    nonisolated static func selectedRootIsVault(_ root: URL) -> Bool {
        // An app's own folder is a container whatever it holds: no need to
        // list it, and callers ask on the main thread.
        if isAppDocumentsRoot(root.path) { return false }
        var isDirectory: ObjCBool = false
        let hasOwnConfig = FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".obsidian", isDirectory: true).path,
            isDirectory: &isDirectory
        ) && isDirectory.boolValue
        return rootIsItselfVault(
            isAppDocumentsRoot: isAppDocumentsRoot(root.path),
            hasOwnConfig: hasOwnConfig,
            hasVaultSubfolders: !(vaultSubfolderNames(in: root) ?? []).isEmpty
        )
    }

    /// Whether `path` is an app's own folder as the folder picker hands it
    /// out: `…/Containers/Data/Application/<UUID>/Documents` for "On My
    /// iPhone" → the app, `…/Mobile Documents/<container>/Documents` for the
    /// app's folder in iCloud Drive. That is the only form in which Obsidian's
    /// folder reaches this app — its name on disk is `Documents`, never
    /// `Obsidian` (read on a device and on the iOS 18 and 26 simulators,
    /// #270). The path cannot tell which app the folder belongs to. Pure, so
    /// every site that classifies the selected folder decides alike.
    nonisolated static func isAppDocumentsRoot(_ path: String) -> Bool {
        let parts = (path as NSString).pathComponents.filter { $0 != "/" }
        guard parts.count >= 3, parts[parts.count - 1] == "Documents" else { return false }
        let owner = parts[parts.count - 2]
        let above = parts[parts.count - 3]
        if above == "Application" {
            return parts.count >= 5
                && parts[parts.count - 4] == "Data"
                && parts[parts.count - 5] == "Containers"
                && UUID(uuidString: owner) != nil
        }
        // `com~apple~CloudDocs` is iCloud Drive itself; its `Documents` is a
        // folder of the user's, not an app's.
        return above == "Mobile Documents" && owner != "com~apple~CloudDocs"
    }

    /// Where a picked folder lies, as far as its path tells (#270).
    enum SelectedFolderPlace: Equatable, Sendable {
        /// An app's own folder — the form Obsidian's folder comes in.
        case appFolder
        /// Somewhere below an app's own folder: a vault, or a folder in one.
        case insideAppFolder
        /// A folder of the user's in "On My iPhone" or iCloud Drive, or any
        /// other provider's: no app lists vaults from it.
        case elsewhere
    }

    nonisolated static func selectedFolderPlace(_ path: String) -> SelectedFolderPlace {
        if isAppDocumentsRoot(path) { return .appFolder }
        var parent = (path as NSString).deletingLastPathComponent
        while parent.count > 1 {
            if isAppDocumentsRoot(parent) { return .insideAppFolder }
            parent = (parent as NSString).deletingLastPathComponent
        }
        return .elsewhere
    }

    /// Whether a picked folder may become the Obsidian folder. Pure: the
    /// caller supplies what it read from the disk.
    ///
    /// A first selection is accepted only for an app's own folder that holds
    /// a vault. The name of the folder says nothing: Obsidian's folder is
    /// `Documents` on disk, and a folder named "Obsidian" is always one the
    /// user made — the place where a vault syncs in full and never appears
    /// in Obsidian (#270). The path cannot tell Obsidian's folder from
    /// another app's, so a vault inside it is still asked for.
    ///
    /// An install that already syncs keeps the rule it was set up under,
    /// name check included: refusing the folder its vaults live in would
    /// leave them unreachable, and nothing is moved for the user (decisions
    /// 002, 003).
    nonisolated static func folderSelectionVerdict(
        path: String,
        mode: FolderSelectionMode,
        hasOwnConfig: Bool,
        hasVaultSubfolders: Bool
    ) -> FolderSelectionVerdict {
        switch mode {
        case .existingInstall:
            let isNamedObsidian = (path as NSString).lastPathComponent
                .compare("Obsidian", options: .caseInsensitive) == .orderedSame
            return isNamedObsidian || hasOwnConfig || hasVaultSubfolders ? .accepted : .notAnObsidianFolder
        case .firstSelection:
            switch selectedFolderPlace(path) {
            case .appFolder:
                return hasVaultSubfolders ? .accepted : .appFolderWithoutVault
            case .insideAppFolder:
                return .insideAppFolder
            case .elsewhere:
                return .outsideAppFolder
            }
        }
    }

    /// Why a just-picked root deserves a one-time advisory (#95).
    enum SelectionAdvisoryKind: Equatable, Sendable {
        /// The root lives in iCloud Drive: iCloud keeps files as dataless
        /// placeholders the engine cannot read reliably — sync stalls and
        /// conflict churn, the #79 class one level up.
        case iCloudRoot
        /// The root is itself a single vault (the #45 follow-up nesting trap).
        case rootIsVault
    }

    /// Pure classification (unit-testable): the iCloud advisory wins over the
    /// vault-as-root advisory — re-selecting "On My iPhone → Obsidian" fixes
    /// both, and only one advisory alert is ever presented per grant.
    nonisolated static func selectionAdvisoryKind(
        isUbiquitous: Bool,
        pickedFolderIsVault: Bool
    ) -> SelectionAdvisoryKind? {
        if isUbiquitous { return .iCloudRoot }
        if pickedFolderIsVault { return .rootIsVault }
        return nil
    }

    /// Pure path heuristic for iCloud Drive containers: every iCloud Drive
    /// path (com~apple~CloudDocs and app containers like iCloud~md~obsidian)
    /// runs through "…/Mobile Documents/…".
    nonisolated static func pathLooksUbiquitous(_ path: String) -> Bool {
        path.contains("/Mobile Documents/")
    }

    /// Live iCloud check: the resource key where iOS reports it, plus the
    /// path fallback for roots the key misses. Warn-only — never blocks the
    /// grant and never moves anything (safety rule 2).
    nonisolated static func urlLooksUbiquitous(_ url: URL) -> Bool {
        if (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true {
            return true
        }
        return pathLooksUbiquitous(url.path)
    }

    // MARK: - Path Helpers

    /// The base path of the Obsidian directory, if accessible.
    var obsidianBasePath: String? {
        obsidianDirectoryURL?.path
    }

    // MARK: - Pending Share Auto-Accept

    /// Accept a pending folder share, syncing it into its own subdirectory under
    /// the Obsidian directory. Each vault is mapped to a distinct local path so
    /// two shares can never be merged into one directory and pushed back to both
    /// peers (issue #45). See `resolveSharePath` for the exact mapping rule.
    ///
    /// A target holding anything beyond `.obsidian` yields `.needsMergeConfirmation`
    /// (#54) unless it is `confirmedPath`, the path a merge question named and the
    /// user said yes to; a share now placed elsewhere is `.placementChanged` (#552).
    func acceptPendingShare(
        folder: SyncthingManager.PendingFolderInfo,
        syncthingManager: SyncthingManager,
        confirmedPath: String? = nil
    ) -> PendingShareAcceptOutcome {
        // An accept of this share the engine has not confirmed yet is
        // settled before anything is decided (#341): one that landed
        // meanwhile is this accept having worked, and one still queued
        // would only get the same answer — and its folder, holding the
        // engine's marker by now, would read as one with files.
        switch syncthingManager.settleAwaitedAccept(folder.id) {
        case .landed:
            return .accepted
        case .stillQueued:
            return .notConfirmed(note: SyncthingManager.acceptNotConfirmedNote)
        case .notAwaited, .gone:
            break
        }
        let placement: SharePlacement
        switch sharePlacement(
            folderID: folder.id,
            label: folder.label,
            syncthingManager: syncthingManager,
            confirmedPath: confirmedPath
        ) {
        case .refused(let message):
            return .refused(message: message)
        case .decided(let decided):
            placement = decided
        }
        let decision = placement.decision
        if let confirmedPath,
           case .changed(let targetName, let holdsFiles) = Self.placementAfterConfirmation(
               confirmedPath: confirmedPath,
               decision: decision
           ) {
            // Placed again on the inputs of this moment, the share goes
            // elsewhere than the question named: the yes is not consent for
            // that folder, and nothing is accepted (#552).
            logger.info("Share not accepted: its folder changed while the merge question was open (holdsFiles=\(holdsFiles))")
            return .placementChanged(targetName: targetName, holdsFiles: holdsFiles)
        }
        let folderName = placement.folderName
        let manualTarget = placement.manualTarget
        let manualTargetConsented = placement.manualTargetConsented
        let basePath = placement.basePath
        let rootIsVault = placement.rootIsVault
        let occupied = placement.occupied

        let path: String
        switch decision {
        case .refused(let message):
            // Either the selected root is itself (or lies inside) another
            // folder's synced directory (#45 follow-up), or the stored manual
            // target has become unsafe. Refuse with guidance; the share stays
            // pending until the user acts.
            logger.error("Refusing share because no safe location exists (manual=\(manualTarget != nil), rootIsVault=\(rootIsVault), occupiedCount=\(occupied.count))")
            return .refused(message: message)
        case .requiresMergeConfirmation(let targetPath, let targetName):
            // The label-derived target already holds content the engine would
            // merge with the share and push to every peer (#54). Only an
            // explicit, informed accept may do that — hand the decision back.
            logger.info("Share needs merge confirmation")
            return .needsMergeConfirmation(path: targetPath, targetName: targetName)
        case .path(let resolved):
            path = resolved
        }

        // The local vault keeps the user's chosen name when one exists; the
        // share label on the offering devices is untouched either way (#52).
        let label = manualTarget ?? folderName
        logger.info("Accepting share (manual=\(manualTarget != nil), rootIsVault=\(rootIsVault), occupiedCount=\(occupied.count), confirmed=\(confirmedPath != nil))")

        if let err = syncthingManager.acceptPendingFolder(
            folderID: folder.id,
            label: label,
            path: path,
            root: basePath,
            consentedPath: Self.bridgeConsent(
                path: path,
                manualTargetConsented: manualTargetConsented,
                confirmedPath: confirmedPath
            )
        ) {
            if let note = SyncthingManager.acceptNotConfirmedNote(forAnswer: err) {
                // Not a refusal: the accept may still land (#341). What
                // follows any confirmed accept runs in the manager once it
                // lands. The chosen name is recorded only below, for an
                // accept answered in time: it is consent for later accepts
                // into that directory (#52), and a late landing is not
                // checked against the selected folder when it lands (#517).
                return .notConfirmed(note: note)
            }
            return .refused(message: Self.presentable(engineRefusal: err))
        }

        // The chosen name now stands for this directory under this selected
        // folder: an empty target, or one the user just confirmed.
        if let manualTarget, !manualTargetConsented {
            ManualShareTargetStore.setTarget(
                manualTarget,
                forFolder: folder.id,
                underRoot: ManualShareTargetStore.rootKey(basePath)
            )
        }

        // The path mapping (#25), the vault scan and the rest of what follows
        // a confirmed accept ran in the manager's accept, the same steps a
        // late landing gets (#341).
        logger.info("Auto-accepted pending share")
        return .accepted
    }

    /// Everything an accept decides before it acts: the target decision and
    /// the inputs it was made from (kept for the accept's log line).
    private struct SharePlacement {
        let decision: ShareTargetDecision
        let folderName: String
        let manualTarget: String?
        /// The target was chosen, or confirmed, under the folder that is
        /// selected now.
        let manualTargetConsented: Bool
        let basePath: String
        let rootIsVault: Bool
        let occupied: Set<String>
    }

    private enum SharePlacementResult {
        case refused(String)
        case decided(SharePlacement)
    }

    /// The placement decision for a share — computed in exactly one place, so
    /// the accept and the read-only preview (`previewShareDestination`) can
    /// never disagree.
    private func sharePlacement(
        folderID: String,
        label: String,
        syncthingManager: SyncthingManager,
        confirmedPath: String?
    ) -> SharePlacementResult {
        // The label as decision 089 point 8 cleans and cuts it, the ID where
        // nothing is left (#320).
        let ruleName = Self.shareFolderName(folderID: folderID, label: label)

        // A manually chosen target (#52) wins over the label-derived mapping.
        // The record survives folder removal, so remove + re-accept lands the
        // share back where the user put it, never silently at the label default.
        let manualTarget = ManualShareTargetStore.target(forFolder: folderID)

        guard let basePath = obsidianBasePath,
              let baseURL = obsidianDirectoryURL else {
            return .refused(L10n.tr("Obsidian directory not accessible."))
        }

        let rootIsVault = Self.selectedRootIsVault(baseURL)

        // The record is a folder name; the consent it stands for was given
        // for one directory. Under another selected folder the same name is
        // another directory, and whatever it holds was never agreed to (#270).
        let manualTargetConsented = manualTarget != nil
            && ManualShareTargetStore.consentRoot(forFolder: folderID) == ManualShareTargetStore.rootKey(basePath)

        // Canonical, lowercased paths already held by *other* folders. The share
        // must never reuse one of these — that is exactly the merge that corrupts
        // both vaults (#45). `folders` is refreshed synchronously after every
        // accept, so sequential auto-accepts each see the prior vault's path.
        let occupied = Set(syncthingManager.folders.map {
            FolderPathReconciler.canonical($0.path).lowercased()
        })

        // A vault an earlier VaultSync accepted goes back to its folder
        // (#320), before the rule's name is checked: a folder that lies
        // there is a name that works.
        let folderName = Self.placedShareFolderName(
            ruleName: ruleName,
            earlierName: Self.shareFolderNameBefore320(folderID: folderID, label: label),
            rawRoot: basePath,
            occupiedCanonLower: occupied,
            canonicalize: FolderPathReconciler.canonical,
            directoryExists: { path in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
                    && isDirectory.boolValue
            }
        )

        // The label has to name a folder only when the target is derived
        // from it: a recorded target keeps its place whatever the offering
        // device calls the share now.
        guard manualTarget != nil || Self.isUsableDirectoryName(folderName) else {
            return .refused(L10n.fmt("Invalid folder name: '%@'", folderName))
        }

        let decision = Self.resolveAcceptPath(
            manualTarget: manualTarget,
            manualTargetConsented: manualTargetConsented,
            rawRoot: basePath,
            rootIsVault: rootIsVault,
            folderName: folderName,
            occupiedCanonLower: occupied,
            confirmedPath: confirmedPath,
            canonicalize: FolderPathReconciler.canonical,
            // Full listing, hidden entries included — a `.stfolder` marker or
            // hidden leftover is exactly what must disqualify a target (#54).
            // nil covers both "does not exist" and "unreadable": the Go hard
            // floor re-checks on its own and refuses what it cannot verify.
            listingFor: { try? FileManager.default.contentsOfDirectory(atPath: $0) }
        )
        return .decided(SharePlacement(
            decision: decision,
            folderName: folderName,
            manualTarget: manualTarget,
            manualTargetConsented: manualTargetConsented,
            basePath: basePath,
            rootIsVault: rootIsVault,
            occupied: occupied
        ))
    }

    /// Where a share with this folder ID and label would land if it arrived
    /// now — the accept's own decision, without accepting anything (#174: the
    /// Add Hub sheet names the destination before the Hub shares the vault).
    /// Nil while the Obsidian folder is not connected. Advisory only: the
    /// accept decides again, on settled paths, when the share arrives.
    func previewShareDestination(
        folderID: String,
        label: String,
        syncthingManager: SyncthingManager
    ) -> ShareTargetDecision? {
        guard isAccessible, obsidianBasePath != nil else { return nil }
        switch sharePlacement(folderID: folderID, label: label, syncthingManager: syncthingManager, confirmedPath: nil) {
        case .refused(let message):
            return .refused(message: message)
        case .decided(let placement):
            return placement.decision
        }
    }

    /// Decide the local directory an incoming share syncs into, guaranteeing it
    /// never *overlaps* a path already held by a different folder — neither the
    /// same directory (the #45 merge) nor one nested inside it. A nested share
    /// is the same corruption one level down: the outer folder scans the inner
    /// vault's files as its own content and syncs them to its peers, and a peer
    /// deleting that stray copy propagates the deletion into the inner vault
    /// everywhere (#45 follow-up).
    ///
    /// The Obsidian root is a pure container: each vault gets its own
    /// subdirectory `root/<name>`, and no share ever syncs into the root
    /// itself (#270, decision 058). Obsidian lists the direct subfolders of
    /// its folder as vaults and nothing else, so a share collapsed into the
    /// root arrives in full and never appears there. The two shortcuts that
    /// did collapse are gone: one fired when the label matched the root's
    /// name on disk — which for Obsidian's folder is `Documents` — the other
    /// when the root held a `.obsidian/` and no vault subfolder. A genuine
    /// name clash between two vaults is disambiguated deterministically
    /// (`<name> (2)`, `(3)`, …) rather than silently merged.
    ///
    /// Returns nil when NO safe location exists: once the root itself is (or
    /// lies inside) another folder's directory, every possible subdirectory
    /// would sit inside that folder's synced tree — exactly the vault-as-root
    /// setup from the #45 follow-up report. The caller refuses the share with
    /// guidance to re-select the container folder instead of silently nesting.
    ///
    /// Pure (no filesystem, no bridge) so the collision logic is exhaustively
    /// unit-testable; `canonicalize` is injected (production:
    /// `FolderPathReconciler.canonical`). Membership is tested case-insensitively
    /// because the iOS data volume is case-folding APFS.
    nonisolated static func resolveSharePath(
        rawRoot: String,
        folderName: String,
        occupiedCanonLower: Set<String>,
        canonicalize: (String) -> String
    ) -> String? {
        func overlapsOccupied(_ candidate: String) -> Bool {
            overlaps(candidate, occupiedCanonLower: occupiedCanonLower, canonicalize: canonicalize)
        }

        // Once the root is — or lies inside — an occupied directory, every
        // subdirectory would nest this share inside an existing folder's synced
        // tree. There is no safe location under this root at all.
        if rootIsCompromised(rawRoot, occupiedCanonLower: occupiedCanonLower, canonicalize: canonicalize) {
            return nil
        }

        // Default: the vault's own subdirectory under the root.
        let subfolder = (rawRoot as NSString).appendingPathComponent(folderName)
        if !overlapsOccupied(subfolder) {
            return subfolder
        }

        // Name clash with another vault — append the first free numeric suffix.
        // Terminates: the root is outside every occupied directory here, so
        // each occupied path can block at most finitely many candidates.
        var suffix = 2
        while true {
            let candidate = (rawRoot as NSString).appendingPathComponent("\(folderName) (\(suffix))")
            if !overlapsOccupied(candidate) {
                return candidate
            }
            suffix += 1
        }
    }

    /// Whether the candidate is one of the occupied directories, lies inside
    /// one, or holds one — any of these mixes two folders' contents (#45).
    /// Shared by the label-derived mapping (`resolveSharePath`) and the manual
    /// target validation (#52) so the two accept paths can never disagree on
    /// what counts as an overlap. Case-insensitive: case-folding APFS.
    nonisolated private static func overlaps(
        _ candidate: String,
        occupiedCanonLower: Set<String>,
        canonicalize: (String) -> String
    ) -> Bool {
        let c = canonicalize(candidate).lowercased()
        return occupiedCanonLower.contains { occ in
            occ == c || occ.hasPrefix(c + "/") || c.hasPrefix(occ + "/")
        }
    }

    /// Whether the root itself is — or lies inside — an occupied directory.
    /// Then every subdirectory would nest inside an existing folder's synced
    /// tree, so no safe location exists under this root at all (#45 follow-up).
    nonisolated private static func rootIsCompromised(
        _ rawRoot: String,
        occupiedCanonLower: Set<String>,
        canonicalize: (String) -> String
    ) -> Bool {
        let rootCanon = canonicalize(rawRoot).lowercased()
        return occupiedCanonLower.contains { occ in
            occ == rootCanon || rootCanon.hasPrefix(occ + "/")
        }
    }

    // MARK: - Manual Share Target (#52)

    /// Decide where a pending share syncs: a manually chosen target recorded
    /// earlier (#52) wins over the label-derived mapping. An override that has
    /// become unsafe is refused with guidance — never silently replaced by the
    /// share-label default, because the user chose that location deliberately
    /// and accepting somewhere else would split the vault across two
    /// directories. The override path is NOT required to be empty: after
    /// remove + re-accept it legitimately holds this same share's earlier
    /// content (exactly like the label-default path on a plain re-accept).
    ///
    /// That holds for the selected folder the target was chosen under
    /// (`manualTargetConsented`). The record is only a name: under another
    /// selected folder it names another directory, and a directory there
    /// that holds files is a merge nobody agreed to. It then needs the same
    /// confirmation as a label-derived target (#270, #54).
    ///
    /// The label-derived target, by contrast, carries no recorded consent: if
    /// the resolved directory (label default or numeric-suffix
    /// disambiguation alike) already holds anything beyond `.obsidian`,
    /// accepting would merge two content sets and push the mix to every peer
    /// (#54). Unless `confirmedPath` is that directory's path, which the user
    /// said yes to, the decision is handed back as `.requiresMergeConfirmation` — never
    /// silently diverted to a different location (006's rejected fallback) and
    /// never silently merged. `listingFor` returns a directory's full listing
    /// (hidden entries included) or nil when it does not exist — injected so
    /// the rule is unit-testable without the filesystem.
    ///
    /// `rootIsVault` — the selected folder is itself a vault
    /// (`rootIsItselfVault`): the label-derived mapping then has no place for
    /// the share. Syncing into the root would put it where the user's vault
    /// is; a subfolder would bury it inside that vault, where Obsidian shows
    /// a folder, not a vault. It is refused with the way out (#270).
    nonisolated static func resolveAcceptPath(
        manualTarget: String?,
        manualTargetConsented: Bool,
        rawRoot: String,
        rootIsVault: Bool,
        folderName: String,
        occupiedCanonLower: Set<String>,
        confirmedPath: String?,
        canonicalize: (String) -> String,
        listingFor: (String) -> [String]?
    ) -> ShareTargetDecision {
        func confirmed(_ candidate: String) -> Bool {
            confirmedPath.map { samePath($0, candidate) } ?? false
        }
        if let target = manualTarget {
            let candidate = (rawRoot as NSString).appendingPathComponent(target)
            if rootIsCompromised(rawRoot, occupiedCanonLower: occupiedCanonLower, canonicalize: canonicalize)
                || overlaps(candidate, occupiedCanonLower: occupiedCanonLower, canonicalize: canonicalize) {
                return .refused(message: L10n.fmt(
                    "This share is set to sync into \"%@\", but that location now overlaps a folder another vault already syncs. Tap \"Choose Vault…\" on the share to pick a new location, or remove the vault that syncs there, then accept the share again.",
                    target
                ))
            }
            if !manualTargetConsented,
               !confirmed(candidate),
               let entries = listingFor(candidate),
               !isEmptyVaultListing(entries) {
                return .requiresMergeConfirmation(path: candidate, targetName: target)
            }
            return .path(candidate)
        }

        guard !rootIsVault, let path = resolveSharePath(
            rawRoot: rawRoot,
            folderName: folderName,
            occupiedCanonLower: occupiedCanonLower,
            canonicalize: canonicalize
        ) else {
            return .refused(message: noOwnFolderRefusal(
                rawRoot: rawRoot,
                occupiedCanonLower: occupiedCanonLower,
                canonicalize: canonicalize
            ))
        }

        if !confirmed(path),
           let entries = listingFor(path),
           !isEmptyVaultListing(entries) {
            return .requiresMergeConfirmation(
                path: path,
                targetName: (path as NSString).lastPathComponent
            )
        }
        return .path(path)
    }

    /// Two paths are the same only byte for byte, as Go's `==` compares them
    /// in the bridge: Swift's `==` takes NFC and NFD for equal, and a yes for
    /// one spelling is no yes for another (#552).
    nonisolated static func samePath(_ a: String, _ b: String) -> Bool {
        a.utf8.elementsEqual(b.utf8)
    }

    /// The path the bridge may combine with the share: the merge question's path
    /// once the user said yes to it, else a target recorded under the folder the
    /// user gave VaultSync access to (#52/006). The bridge refuses any other (#552).
    nonisolated static func bridgeConsent(path: String, manualTargetConsented: Bool, confirmedPath: String?) -> String? {
        if let confirmedPath { return confirmedPath }
        return manualTargetConsented ? path : nil
    }

    /// What a yes to the merge question finds when the share is placed again
    /// on the inputs of the yes (#552).
    nonisolated static func placementAfterConfirmation(
        confirmedPath: String,
        decision: ShareTargetDecision
    ) -> ConfirmedPlacement {
        switch decision {
        case .path(let path):
            return samePath(path, confirmedPath)
                ? .holds
                : .changed(targetName: (path as NSString).lastPathComponent, holdsFiles: false)
        case .requiresMergeConfirmation(let path, let targetName):
            return samePath(path, confirmedPath) ? .holds : .changed(targetName: targetName, holdsFiles: true)
        case .refused:
            return .refused
        }
    }

    /// Why a share has no folder of its own to go to, with the way out that
    /// exists for the case. When an app's own folder is selected and a vault
    /// syncs straight into it — the install #270 is about — "re-select the
    /// folder that contains your vaults" names the folder that is already
    /// selected. The way out there is to give that vault its own folder.
    nonisolated private static func noOwnFolderRefusal(
        rawRoot: String,
        occupiedCanonLower: Set<String>,
        canonicalize: (String) -> String
    ) -> String {
        if isAppDocumentsRoot(rawRoot), occupiedCanonLower.contains(canonicalize(rawRoot).lowercased()) {
            return L10n.tr("A vault already syncs straight into the folder you selected, so no other vault can get a folder of its own there. Remove that vault on this iPhone, then accept that vault again under Pending Shares once it shows there — it gets its own folder. Accept this share after that.")
        }
        return L10n.tr("This share needs its own folder, but the folder selected for VaultSync is itself a vault, so everything inside it belongs to that vault. Re-select the folder that contains your vaults (\"On My iPhone\" → \"Obsidian\") — new vaults then sync side by side instead of inside each other.")
    }

    /// Validate a manually chosen share target (issue #52): `name` — a picked
    /// existing vault or a new-folder name — becomes `root/<sanitized name>`.
    /// Refusal messages name the folder, the reason, and the user's next step.
    /// Pure: the caller supplies the target's directory listing
    /// (`targetEntries`; nil when the directory does not exist yet, hidden
    /// entries included otherwise) so every rule is unit-testable without the
    /// filesystem.
    ///
    /// Only *empty* vaults are eligible as existing targets: linking a share
    /// to a folder that already holds content would merge two content sets,
    /// which needs its own safety design (out of scope for #52).
    ///
    /// `rootIsVault`: a new choice under a selected folder that is itself a
    /// vault is refused like a label-derived target — `root/<name>` would lie
    /// inside that vault, where Obsidian shows a folder, not a vault (#270).
    /// A target recorded earlier is not validated here and keeps its place
    /// (`resolveAcceptPath`).
    nonisolated static func validateManualTarget(
        rawRoot: String,
        rootIsVault: Bool,
        name: String,
        occupiedCanonLower: Set<String>,
        targetEntries: [String]?,
        canonicalize: (String) -> String
    ) -> ShareTargetDecision {
        let folderName = sanitizeDirectoryName(name)
        guard isUsableDirectoryName(folderName) else {
            return .refused(message: L10n.tr("Enter a folder name."))
        }
        if rootIsVault
            || rootIsCompromised(rawRoot, occupiedCanonLower: occupiedCanonLower, canonicalize: canonicalize) {
            return .refused(message: noOwnFolderRefusal(
                rawRoot: rawRoot,
                occupiedCanonLower: occupiedCanonLower,
                canonicalize: canonicalize
            ))
        }
        let candidate = (rawRoot as NSString).appendingPathComponent(folderName)
        if overlaps(candidate, occupiedCanonLower: occupiedCanonLower, canonicalize: canonicalize) {
            return .refused(message: L10n.fmt(
                "The target folder \"%@\" is already synced by another vault — the same folder, or one above or inside it. Choose a different folder, or remove the vault that syncs there first.",
                folderName
            ))
        }
        if let entries = targetEntries, !isEmptyVaultListing(entries) {
            return .refused(message: L10n.fmt(
                "The folder \"%@\" already contains files. A share can only be linked to an empty vault — choose an empty vault, or enter a new folder name.",
                folderName
            ))
        }
        return .path(candidate)
    }

    /// True when a directory listing qualifies as an *empty vault*: nothing
    /// inside except (at most) Obsidian's `.obsidian` configuration folder.
    /// Anything else — notes, a `.stfolder` sync marker, hidden leftovers —
    /// disqualifies the directory, because linking a share there would merge
    /// two content sets. Case-insensitive: case-folding APFS.
    nonisolated static func isEmptyVaultListing(_ entries: [String]) -> Bool {
        entries.allSatisfy { $0.compare(".obsidian", options: .caseInsensitive) == .orderedSame }
    }

    /// Accept a pending share into a target the user picked (issue #52): an
    /// existing empty vault under the Obsidian directory, or a new folder with
    /// a custom name. Records the choice so any later re-accept (after the
    /// user removes the vault) returns to this location instead of the
    /// share-label default. Returns nil on success, error message on failure.
    func acceptPendingShare(
        folder: SyncthingManager.PendingFolderInfo,
        intoTargetNamed targetName: String,
        syncthingManager: SyncthingManager
    ) -> String? {
        // The same settling as the default path's (#341): a landed accept is
        // done, one still queued gets its note, and no second folder is
        // chosen for it.
        switch syncthingManager.settleAwaitedAccept(folder.id) {
        case .landed:
            return nil
        case .stillQueued:
            return SyncthingManager.acceptNotConfirmedNote
        case .notAwaited, .gone:
            break
        }
        guard let basePath = obsidianBasePath,
              let baseURL = obsidianDirectoryURL else {
            return L10n.tr("Obsidian directory not accessible.")
        }

        let occupied = Set(syncthingManager.folders.map {
            FolderPathReconciler.canonical($0.path).lowercased()
        })

        // Full listing, hidden entries included: a `.stfolder` marker or a
        // hidden leftover must disqualify a target, so an enumeration that
        // skips hidden files would hide exactly what matters.
        let sanitized = Self.sanitizeDirectoryName(targetName)
        let targetURL = baseURL.appendingPathComponent(sanitized, isDirectory: true)
        let entries = try? FileManager.default.contentsOfDirectory(atPath: targetURL.path)

        let decision = Self.validateManualTarget(
            rawRoot: basePath,
            rootIsVault: Self.selectedRootIsVault(baseURL),
            name: targetName,
            occupiedCanonLower: occupied,
            targetEntries: entries,
            canonicalize: FolderPathReconciler.canonical
        )

        switch decision {
        case .refused(let message):
            logger.error("Refusing unsafe manual share target")
            return message
        case .requiresMergeConfirmation:
            // Unreachable from validateManualTarget — #52 targets must be
            // empty. Refuse defensively rather than trust the impossible.
            return L10n.fmt(
                "The folder \"%@\" already contains files. A share can only be linked to an empty vault — choose an empty vault, or enter a new folder name.",
                sanitized
            )
        case .path(let path):
            // Validated empty above — the Go hard floor re-checks (#54).
            if let err = syncthingManager.acceptPendingFolder(
                folderID: folder.id,
                label: sanitized,
                path: path,
                root: basePath,
                consentedPath: nil
            ) {
                // Shown in the picker as it is, a note and not a refusal
                // (#341). The choice is not recorded, also not once the
                // accept lands: it is consent for later accepts into that
                // directory (#52), and a late landing is not checked against
                // the selected folder when it lands (#517).
                return SyncthingManager.acceptNotConfirmedNote(forAnswer: err)
                    ?? Self.presentable(engineRefusal: err)
            }
            // Only a successful accept records the choice — a failed one must
            // not pin future auto-accepts to a target that never materialized.
            ManualShareTargetStore.setTarget(
                sanitized,
                forFolder: folder.id,
                underRoot: ManualShareTargetStore.rootKey(basePath)
            )
            // The path mapping and the vault scan ran in the manager's
            // accept, as for a late landing (#341).
            logger.info("Accepted pending share into manual target")
            return nil
        }
    }

    /// Names of existing subdirectories under the Obsidian root that qualify
    /// as manual share targets (#52): empty vaults (nothing inside except at
    /// most `.obsidian`) whose path does not overlap any configured folder's.
    /// The picker lists these; everything else is reachable only as a newly
    /// created folder.
    func eligibleShareTargets(syncthingManager: SyncthingManager) -> [String] {
        guard let baseURL = obsidianDirectoryURL,
              let basePath = obsidianBasePath else {
            return []
        }
        let occupied = Set(syncthingManager.folders.map {
            FolderPathReconciler.canonical($0.path).lowercased()
        })
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: baseURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let rootIsVault = Self.selectedRootIsVault(baseURL)
        return contents.compactMap { itemURL -> String? in
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: itemURL.path, isDirectory: &isDir), isDir.boolValue else {
                return nil
            }
            let name = itemURL.lastPathComponent
            // A name that changes under sanitization would be validated (and
            // created) as a different directory than the one listed — skip it.
            guard Self.sanitizeDirectoryName(name) == name else { return nil }
            guard let entries = try? fm.contentsOfDirectory(atPath: itemURL.path) else { return nil }
            guard case .path = Self.validateManualTarget(
                rawRoot: basePath,
                rootIsVault: rootIsVault,
                name: name,
                occupiedCanonLower: occupied,
                targetEntries: entries,
                canonicalize: FolderPathReconciler.canonical
            ) else {
                return nil
            }
            return name
        }.sorted()
    }

    /// What the user reads when the engine itself refuses an accept. With
    /// this, every message an accept returns is ready to show as it is: the
    /// placement rules' refusals are guidance written for the user, and only
    /// the engine's own text goes through the error mapper — which would
    /// turn guidance into "unexpected error" (#270).
    nonisolated static func presentable(engineRefusal raw: String) -> String {
        SyncUserError.from(rawMessage: raw, fallbackTitle: L10n.tr("Could Not Accept Share")).userVisibleDescription
    }

    /// The name of the folder a share's label gives (decision 089 point 8,
    /// #320): the label without what hides (`CleanLabel`, the rule of the
    /// Hub, the desktop agent and the pairing client), with the separators
    /// every folder name loses (`sanitizeDirectoryName`), cut to at most
    /// 143 bytes between two characters (`CutFolderName`, the cut decision
    /// 089 gives every folder made from a label; each device keeps its own
    /// rules before it, so the names need not match across devices). Where
    /// nothing is left, the vault's ID takes the same steps. A label that
    /// begins with a dot keeps it, and its folder is hidden in Files and
    /// Obsidian, as before. On this iPhone the name is also the vault's
    /// label (`acceptPendingShare`). `clean` and `cut` are the bridge's,
    /// injected for tests.
    nonisolated static func shareFolderName(
        folderID: String,
        label: String,
        clean: (String) -> String = SyncBridgeService.cleanLabel,
        cut: (String) -> String = SyncBridgeService.cutFolderName
    ) -> String {
        func named(_ text: String) -> String {
            cut(sanitizeDirectoryName(clean(text)))
        }
        let fromLabel = named(label)
        return fromLabel.isEmpty ? named(folderID) : fromLabel
    }

    /// The name the rule before #320 gave a share's folder: the label as
    /// the offering device sent it, or the ID for no label, with `/`, `:`
    /// and NUL replaced and whitespace trimmed. Frozen as it was, for one
    /// use: a vault an earlier VaultSync accepted lies under this name, and
    /// `placedShareFolderName` leads it back there when it is accepted
    /// again. Do not remove it: installs from before keep such folders for
    /// as long as their vaults exist. Do not call `sanitizeDirectoryName`
    /// from it either: that is the live rule for a typed name, and a change
    /// there would move this name with it — the vault would then land in a
    /// new, empty folder beside its own.
    nonisolated static func shareFolderNameBefore320(folderID: String, label: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\0")
        return (label.isEmpty ? folderID : label)
            .components(separatedBy: invalid)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Which name a share's folder takes under the selected folder: the
    /// rule's (`shareFolderName(folderID:label:)`), or the earlier rule's
    /// where the vault still lies under it (#320).
    ///
    /// A vault removed on this iPhone and accepted again, the way the app's
    /// own texts lead (#316), goes back to its folder, and the merge
    /// question asks before anything is combined (#54, decision 007). A
    /// vault accepted before #320 lies under the earlier rule's name; for a
    /// label with something that hides, or one past 143 bytes, that is
    /// another name than the rule's. Without this the vault would start in
    /// a new, empty folder beside its own, under a name that looks the
    /// same, and download everything again.
    ///
    /// The earlier name is taken wherever its folder lies on disk, where
    /// the share would go (`resolveSharePath`), also when a folder under the
    /// rule's name lies there too: the earlier name is the label exactly as
    /// sent, while the rule's name is shared by every label that looks the
    /// same, so a folder under it is more likely another vault's, or one
    /// made by hand — and the person cannot tell the two names apart at the
    /// merge question. A vault whose rule name another vault already syncs
    /// under so goes back to its own folder, not to a numbered new one. The
    /// rule's name applies only where the earlier rule's folder is not on
    /// disk. It is checked after this, so a vault from before always finds
    /// its way back to a folder that exists.
    nonisolated static func placedShareFolderName(
        ruleName: String,
        earlierName: String,
        rawRoot: String,
        occupiedCanonLower: Set<String>,
        canonicalize: (String) -> String,
        directoryExists: (String) -> Bool
    ) -> String {
        guard earlierName != ruleName, isUsableDirectoryName(earlierName) else {
            return ruleName
        }
        func target(_ name: String) -> String? {
            resolveSharePath(
                rawRoot: rawRoot,
                folderName: name,
                occupiedCanonLower: occupiedCanonLower,
                canonicalize: canonicalize
            )
        }
        guard let earlierTarget = target(earlierName), directoryExists(earlierTarget) else {
            return ruleName
        }
        return earlierName
    }

    /// Replace characters that are invalid in iOS directory names.
    nonisolated static func sanitizeDirectoryName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\0")
        return name.components(separatedBy: invalid)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether a sanitized name stands for a folder of its own. `.` is the
    /// selected folder itself and `..` the one above it: a share labelled so
    /// would sync into the root or out of it (#270). The Go floor refuses
    /// both as well.
    nonisolated static func isUsableDirectoryName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".."
    }

    // MARK: - Legacy Migration

    private func preparedSelectionAdvisory(
        for url: URL,
        detectedVaults: [String]
    ) -> (message: String?, pickedFolderIsVault: Bool) {
        var pickedConfigIsDirectory: ObjCBool = false
        let pickedFolderHasOwnConfig = FileManager.default.fileExists(
            atPath: url.appendingPathComponent(".obsidian", isDirectory: true).path,
            isDirectory: &pickedConfigIsDirectory
        ) && pickedConfigIsDirectory.boolValue
        let pickedFolderIsVault = Self.rootIsItselfVault(
            isAppDocumentsRoot: Self.isAppDocumentsRoot(url.path),
            hasOwnConfig: pickedFolderHasOwnConfig,
            hasVaultSubfolders: !detectedVaults.isEmpty
        )

        let message: String?
        switch Self.selectionAdvisoryKind(
            isUbiquitous: Self.urlLooksUbiquitous(url),
            pickedFolderIsVault: pickedFolderIsVault
        ) {
        case .iCloudRoot:
            message = L10n.tr("The folder you selected is stored in iCloud Drive. iCloud can keep files as placeholders that are not fully downloaded on this iPhone, which can stall syncing and create conflicts. For reliable syncing, use your vaults under \"On My iPhone\" → \"Obsidian\" and select that folder instead.")
        case .rootIsVault:
            message = L10n.tr("The folder you selected is itself a vault. A vault that already syncs here keeps syncing, but a new share needs a folder of its own and cannot be accepted here. Select the folder that contains your vaults instead (\"On My iPhone\" → \"Obsidian\").")
        case nil:
            message = nil
        }
        return (message, pickedFolderIsVault)
    }

    /// Remove old per-vault bookmarks after migration to obsidian-root.
    private func cleanupLegacyBookmarks() {
        environment.cleanupLegacyBookmarks()
    }

    private func releaseForegroundLease() {
        let lease = foregroundLease
        foregroundLease = nil
        lease?.release()
    }

    nonisolated static func liveValidationError(for url: URL, mode: FolderSelectionMode) -> String? {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return L10n.tr("Please select a folder. In the picker, tap Browse at the bottom, then \"On My iPhone\" → \"Obsidian\".")
        }

        var selectedConfigIsDirectory: ObjCBool = false
        let selectedFolderContainsVaultConfig = fm.fileExists(
            atPath: url.appendingPathComponent(".obsidian", isDirectory: true).path,
            isDirectory: &selectedConfigIsDirectory
        ) && selectedConfigIsDirectory.boolValue

        guard let contents = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return L10n.tr("VaultSync cannot read this folder. Reopen the picker, tap Browse at the bottom, then select \"On My iPhone\" → \"Obsidian\".")
        }

        let containsVaultSubfolders = contents.contains { itemURL in
            var obsidianIsDirectory: ObjCBool = false
            let configPath = itemURL.appendingPathComponent(".obsidian", isDirectory: true).path
            return fm.fileExists(atPath: configPath, isDirectory: &obsidianIsDirectory) && obsidianIsDirectory.boolValue
        }

        switch folderSelectionVerdict(
            path: url.path,
            mode: mode,
            hasOwnConfig: selectedFolderContainsVaultConfig,
            hasVaultSubfolders: containsVaultSubfolders
        ) {
        case .accepted:
            return nil
        case .notAnObsidianFolder:
            return L10n.tr("This folder does not look like your Obsidian directory yet. In the picker, tap Browse at the bottom, then \"On My iPhone\" → \"Obsidian\".")
        case .insideAppFolder:
            return L10n.tr("The folder you selected lies inside an app's folder — it is a single vault or a folder within one. Select the folder that contains your vaults instead: in the picker, tap Browse at the bottom, then \"On My iPhone\" → \"Obsidian\", and tap Open there, without opening one of your vaults.")
        case .outsideAppFolder:
            return L10n.tr("This folder is not Obsidian's own folder, so vaults synced into it would never appear in Obsidian. In the picker, tap Browse at the bottom, then \"On My iPhone\" → \"Obsidian\". If two folders there are named \"Obsidian\", Obsidian's own is the one that holds the vault you created in Obsidian on this iPhone, and it may carry Obsidian's icon; the other was made by hand. If no \"Obsidian\" there holds a vault you created in Obsidian on this iPhone, open Obsidian, create one with \"Store in iCloud\" turned off, and try again.")
        case .appFolderWithoutVault:
            return L10n.tr("This folder does not hold a vault yet. Open Obsidian, create a vault with \"Store in iCloud\" turned off, then tap Browse at the bottom of the picker and choose \"On My iPhone\" → \"Obsidian\" again.")
        }
    }

    private func markReconnectRequired(reason: String) {
        obsidianDirectoryURL = nil
        isAccessible = false
        detectedVaults = []
        needsReconnect = true
        accessIssue = SyncUserError(
            category: .fileAccess,
            title: L10n.tr("Reconnect Obsidian Directory"),
            message: reason,
            remediation: L10n.tr("Open the folder picker again and select your Obsidian directory."),
            technicalDetails: reason
        )
    }

    // MARK: - Test hooks

    #if DEBUG
    /// LAB: seed the published access state for a design-preview fixture run
    /// (#187), where no folder picker can grant real access on a simulator.
    /// Sets only the observable values the UI reads — no bookmark, lease, or
    /// filesystem access happens. Compiled out of release builds.
    func _testSetAccess(accessible: Bool, detectedVaults: [String], obsidianDirectoryURL: URL?) {
        self.obsidianDirectoryURL = obsidianDirectoryURL
        self.detectedVaults = detectedVaults
        isAccessible = accessible
        needsReconnect = false
        accessIssue = nil
    }
    #endif
}

/// Which rule a folder selection is held against (#270).
enum FolderSelectionMode: Equatable, Sendable {
    /// Nothing syncs yet: the folder must be one Obsidian shows vaults from.
    case firstSelection
    /// A vault already syncs on this install: the rule it was set up under
    /// keeps applying.
    case existingInstall
}

/// What `VaultManager.folderSelectionVerdict` decides about a picked folder.
/// Each refusal has its own guidance, because each has a different way out.
enum FolderSelectionVerdict: Equatable, Sendable {
    case accepted
    /// Existing installs: no trace of Obsidian in or on the folder.
    case notAnObsidianFolder
    /// A vault, or a folder in one, was picked instead of the folder above.
    case insideAppFolder
    /// Not an app's folder at all — the folder a user makes when "Obsidian"
    /// is missing under "On My iPhone".
    case outsideAppFolder
    /// An app's own folder that holds no vault.
    case appFolderWithoutVault
}

/// Outcome of deciding where a share may sync: a safe absolute path, a
/// refusal whose message names the folder, the reason, and the user's next
/// step — or a target that exists with content, where only the user may
/// decide whether merging is intended (#54). Top-level value type (not nested
/// in the `@MainActor` class) so the pure decision cores stay callable and
/// comparable from any isolation.
enum ShareTargetDecision: Equatable, Sendable {
    case path(String)
    case refused(message: String)
    case requiresMergeConfirmation(path: String, targetName: String)
}

/// What a yes to the merge question finds when the share is placed again: the
/// folder the question named, or another one (#552).
enum ConfirmedPlacement: Equatable, Sendable {
    case holds
    case changed(targetName: String, holdsFiles: Bool)
    /// The placement refuses; its refusal is the answer.
    case refused
}

/// Outcome of an accept attempt: accepted, refused with a user-facing
/// message, or blocked on the user's explicit merge decision (#54) — the
/// caller presents the confirmation and re-runs the accept with the question's
/// `path` as `confirmedPath`, which re-validates everything at confirm time.
enum PendingShareAcceptOutcome: Equatable, Sendable {
    case accepted
    case refused(message: String)
    case needsMergeConfirmation(path: String, targetName: String)
    /// The yes to the merge question arrived for a folder the share is no
    /// longer placed in: nothing was accepted (#552).
    case placementChanged(targetName: String, holdsFiles: Bool)
    /// Handed to the engine and not confirmed within the bridge's wait: it
    /// may still land, and is not sent again meanwhile (#341).
    case notConfirmed(note: String)
}

/// Sidecar: the local folder name the user manually picked for a share
/// (issue #52), keyed by Syncthing folder ID. Deliberately SURVIVES folder
/// removal — removing a vault and accepting the returning share must land it
/// back in the chosen location, never silently in the share-label default —
/// so `SyncthingManager.removeFolder` must not clear it (unlike the
/// reconciler's rel sidecar, which tracks where a *configured* folder lives).
/// Entries are never pruned: the map stays tiny (one name per manually placed
/// share, ever) and a stale entry is harmless — every accept re-validates it
/// against the overlap guards. Same serialized-queue UserDefaults pattern as
/// `FolderPathReconciler`.
enum ManualShareTargetStore {
    private static let storeKey = "vaultsync.manualShareTargets"
    /// The selected folder each target was chosen under (#270). A separate
    /// map, so a record written by an earlier version — a name without a
    /// folder — reads as "chosen somewhere unknown" and asks once before it
    /// merges into a directory that holds files.
    private static let rootStoreKey = "vaultsync.manualShareTargetRoots"
    private static let queue = DispatchQueue(label: "eu.vaultsync.manualsharetargets.sidecar")

    static func target(forFolder folderID: String) -> String? {
        queue.sync {
            (UserDefaults.standard.dictionary(forKey: storeKey) as? [String: String])?[folderID]
        }
    }

    /// The selected folder the target was chosen, or last confirmed, under —
    /// in the form `rootKey` gives. Nil for a record without one.
    static func consentRoot(forFolder folderID: String) -> String? {
        queue.sync {
            (UserDefaults.standard.dictionary(forKey: rootStoreKey) as? [String: String])?[folderID]
        }
    }

    /// How a selected folder is identified: canonical and lowercased, like
    /// every path comparison of the placement rules. A container move
    /// changes it; the next accept then asks before it merges, which is the
    /// safe side.
    static func rootKey(_ rawRoot: String) -> String {
        FolderPathReconciler.canonical(rawRoot).lowercased()
    }

    /// Keep the chosen folder name and drop the consent it stood for: the
    /// next accept under that name asks before it combines the share with a
    /// directory that holds files. For a vault removed while a copy was
    /// found in its place — the directory of that name is then the copy, and
    /// nobody agreed to sync into that (#315).
    static func forgetConsent(forFolder folderID: String) {
        queue.sync {
            var roots = UserDefaults.standard.dictionary(forKey: rootStoreKey) as? [String: String] ?? [:]
            guard roots[folderID] != nil else { return }
            roots.removeValue(forKey: folderID)
            UserDefaults.standard.set(roots, forKey: rootStoreKey)
        }
    }

    /// Record the chosen folder name and the selected folder it was chosen
    /// under, after a successful accept. Atomic read-modify-write.
    static func setTarget(_ name: String, forFolder folderID: String, underRoot rootKey: String) {
        queue.sync {
            var map = UserDefaults.standard.dictionary(forKey: storeKey) as? [String: String] ?? [:]
            if map[folderID] != name {
                map[folderID] = name
                UserDefaults.standard.set(map, forKey: storeKey)
            }
            var roots = UserDefaults.standard.dictionary(forKey: rootStoreKey) as? [String: String] ?? [:]
            if roots[folderID] != rootKey {
                roots[folderID] = rootKey
                UserDefaults.standard.set(roots, forKey: rootStoreKey)
            }
        }
    }
}
