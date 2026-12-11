import Foundation

enum SyncUserErrorCategory: String, Sendable {
    case network
    case auth
    case config
    case permission
    case validation
    case syncthingNotRunning = "syncthing_not_running"
    case relayUnreachable = "relay_unreachable"
    case relayProvision = "relay_provision"
    case fileAccess = "file_access"
    case folderMarkerMissing = "folder_marker_missing"
    case folderIsACopy = "folder_is_a_copy"
    case folderNotItsDirectory = "folder_not_its_directory"
    case folderUnchecked = "folder_unchecked"
    case folderOverlapsAnotherFolder = "folder_overlaps_another_folder"
    case unknown
}

struct SyncUserError: Identifiable, Equatable, Sendable {
    let category: SyncUserErrorCategory
    let title: String
    let message: String
    let remediation: String
    let technicalDetails: String?

    var id: String {
        "\(category.rawValue)|\(title)|\(message)|\(remediation)|\(technicalDetails ?? "")"
    }

    var userVisibleDescription: String {
        var lines: [String] = [message]
        if !remediation.isEmpty {
            lines.append(L10n.fmt("How to fix: %@", remediation))
        }
        return lines.joined(separator: "\n\n")
    }

    /// Text the app itself wrote for the user — a refusal together with its
    /// way out — shown as it is. `from(rawMessage:)` is for engine errors:
    /// it looks for English fragments of those, guidance contains none, and
    /// so every refusal came out as "VaultSync reported an unexpected
    /// error." with the way out replaced by "retry" (#270).
    static func guidance(_ message: String, title: String) -> SyncUserError {
        SyncUserError(
            category: .config,
            title: title,
            message: message,
            remediation: "",
            technicalDetails: nil
        )
    }

    /// The troubleshooting section for a vault with a copy found in its
    /// place (#315). Its card and its page both link there.
    static let folderIsACopyAnchor = "the-folder-found-is-a-copy"

    /// A vault whose folder is gone, with a copy of it found in its place
    /// (#315): the words of its card under Sync Issues, and the link to the
    /// section that has the rest. The engine's own error for it says that
    /// the path is missing, and its advice — recreate the folder — is what
    /// makes a copy pass for the vault.
    static func folderIsACopy(explanation: String) -> SyncUserError {
        SyncUserError(
            category: .folderIsACopy,
            title: L10n.tr("The Folder Found Is a Copy"),
            message: explanation,
            remediation: "",
            technicalDetails: nil
        )
    }

    /// The engine's refusals of a folder by the record of the directory it
    /// synced in (#329, decision 084), in the bridge's words:
    /// `folderNotItsDirectory` and `folderDirectoryUnchecked` in
    /// go/bridge/folderstorage.go. #329's suite against the real engine
    /// holds them to the bridge.
    private static let engineFolderNotItsDirectory = "folder directory is not the directory this folder synced in"
    private static let engineFolderDirectoryUnchecked = "folder directory could not be checked"

    /// The troubleshooting section for a vault whose place holds another
    /// folder than the one it synced in (#329). Its card and its page both
    /// link there.
    static let folderNotItsDirectoryAnchor = "a-different-folder-is-in-the-vaults-place"

    /// A vault whose own place holds another folder than the one it synced
    /// in (#329, decision 084). The check establishes only that the folder
    /// there is not the one recorded: most often a copy put there by hand,
    /// but also the vault's own folder back from another storage location
    /// with its hidden folder made anew. So the card never calls it a copy
    /// as a fact, and says to keep it until the vault's notes have arrived
    /// and every note it lacks or holds in another text is copied over,
    /// keeping both versions (#598). Nobody selected anything, so the words
    /// of #315's card do not fit. Never to combine the share with that
    /// folder (#331).
    static func folderNotItsDirectory() -> SyncUserError {
        SyncUserError(
            category: .folderNotItsDirectory,
            title: L10n.tr("A Different Folder Is in the Vault's Place"),
            message: L10n.tr("The folder now in this vault's place is not the folder this vault synced in. It may be a copy put there. While this stands, VaultSync syncs nothing into it or out of it, and your notes there stay as they are. If the vault's own folder still exists, move the folder now in its place somewhere else, then put the vault's own folder back under its name. Otherwise, or if this message is still shown afterwards, remove this vault on this iPhone and accept the vault again under Pending Shares once it shows there. If the share then says that its folder already holds files, do not combine them: tap \"Choose Vault…\" and give the vault another folder name. Keep the folder that was in the vault's place until the vault's notes have arrived in its folder. Then copy from it into the vault's folder every note the vault's folder does not have and every note whose text differs, keeping both versions. Delete the folder that was in the vault's place only after that."),
            remediation: "",
            technicalDetails: nil
        )
    }

    /// The troubleshooting section for a vault whose folder could not be
    /// checked (#329).
    static let folderUncheckedAnchor = "folder-could-not-be-checked"

    /// A vault whose folder the engine could not hold against the record of
    /// the directory it synced in, because a read failed (#329, decision
    /// 084). That is no finding about the folder, so the card never says
    /// "copy"; the engine checks again before the next scan.
    static func folderUnchecked(detail: String) -> SyncUserError {
        SyncUserError(
            category: .folderUnchecked,
            title: L10n.tr("Folder Could Not Be Checked"),
            message: L10n.tr("VaultSync could not check that this vault's folder is the folder it synced in, so it does not sync the vault for now. Until the check works, nothing in the folder is changed or sent to your other devices."),
            remediation: L10n.tr("VaultSync tries again by itself. If this message stays, close VaultSync in the app switcher and open it again."),
            technicalDetails: detail
        )
    }

    /// The troubleshooting section for a vault whose own folder overlaps
    /// another vault's (#330).
    static let folderOverlapsAnotherFolderAnchor = "the-folder-found-overlaps-another-vault"

    /// A vault whose folder is gone, with its own folder found where
    /// another vault syncs it, a folder inside it or one around it (#330):
    /// the words of its card, and the link to the section with the rest.
    static func folderOverlapsAnotherFolder(explanation: String) -> SyncUserError {
        SyncUserError(
            category: .folderOverlapsAnotherFolder,
            title: L10n.tr("The Folder Found Overlaps Another Vault"),
            message: explanation,
            remediation: "",
            technicalDetails: nil
        )
    }

    static func from(rawMessage: String, fallbackTitle: String = L10n.tr("Sync Error")) -> SyncUserError {
        let normalized = rawMessage.lowercased()

        // A rescan or filter write the engine refused by the record of the
        // folder's directory (#329) says what the vault's card says. First:
        // the unchecked refusal ends in whatever the failed read said —
        // "permission denied", "timeout" — which no other matcher may take.
        if normalized.contains(engineFolderNotItsDirectory) {
            return folderNotItsDirectory()
        }
        if normalized.contains(engineFolderDirectoryUnchecked) {
            return folderUnchecked(detail: rawMessage)
        }

        if normalized.contains("syncthing not running") || normalized.contains("not running") {
            return SyncUserError(
                category: .syncthingNotRunning,
                title: L10n.tr("Sync Engine Not Running"),
                message: L10n.tr("VaultSync cannot talk to Syncthing right now."),
                remediation: L10n.tr("Keep the app open for a moment and retry. If this persists, restart VaultSync."),
                technicalDetails: rawMessage
            )
        }

        // Syncthing's marker-missing text mentions potential data loss and
        // must never surface raw; matched here too so a failed rescan of an
        // affected folder maps the same way as its folder status (#65).
        if normalized.contains("marker missing") {
            return folderMarkerMissing(detail: rawMessage)
        }

        // The engine's refusal to rescan a folder whose directory is gone.
        // Matched before the generic matchers, where "path" read as a
        // configuration problem (#374).
        if normalized.contains("folder path missing") {
            return folderPathMissing(detail: rawMessage)
        }

        if normalized.contains("keep both target already exists") {
            return SyncUserError(
                category: .config,
                title: L10n.tr("Conflict Resolution Failed"),
                message: L10n.tr("Keep Both did not change any files because the new copy name is already in use."),
                remediation: L10n.tr("Rename the existing copy in Files, then try Keep Both again."),
                technicalDetails: rawMessage
            )
        }

        if normalized.contains("atomic no-replace rename is not supported") {
            return SyncUserError(
                category: .fileAccess,
                title: L10n.tr("Conflict Resolution Failed"),
                message: L10n.tr("Keep Both did not change any files because this storage location does not support safe renaming."),
                remediation: L10n.tr("Resolve this conflict manually in Files without replacing either file."),
                technicalDetails: rawMessage
            )
        }

        if isRelayConnectivityError(normalized) {
            return SyncUserError(
                category: .relayUnreachable,
                title: L10n.tr("Relay Unreachable"),
                message: L10n.tr("VaultSync could not reach the Cloud Relay service."),
                remediation: L10n.tr("Check your internet connection and try the relay health check again on the Plus tab."),
                technicalDetails: rawMessage
            )
        }

        if isNetworkError(normalized) {
            return SyncUserError(
                category: .network,
                title: L10n.tr("Network Error"),
                message: L10n.tr("VaultSync could not complete the request due to a network issue."),
                remediation: L10n.tr("Check your connection and retry."),
                technicalDetails: rawMessage
            )
        }

        if isPermissionError(normalized) {
            return SyncUserError(
                category: .permission,
                title: L10n.tr("Permission Required"),
                message: L10n.tr("VaultSync does not have the required permission for this action."),
                remediation: L10n.tr("Open iOS Settings → VaultSync and check that all permissions are enabled, then retry."),
                technicalDetails: rawMessage
            )
        }

        if isAuthError(normalized) {
            return SyncUserError(
                category: .auth,
                title: L10n.tr("Authentication Error"),
                message: L10n.tr("VaultSync could not verify this request."),
                remediation: L10n.tr("Check your subscription status on the Plus tab and retry. If this persists, restart VaultSync."),
                technicalDetails: rawMessage
            )
        }

        // Device-pairing errors from the bridge (go/bridge/devices.go) — must
        // classify before the generic validation/config matchers so a mistyped
        // or duplicate device ID gets pairing-specific guidance instead of
        // "unexpected error — restart the app" (#93).
        if normalized.contains("invalid device id") {
            return SyncUserError(
                category: .validation,
                title: L10n.tr("Invalid Device ID"),
                message: L10n.tr("The value you entered or scanned is not a valid Syncthing device ID."),
                remediation: L10n.tr("Check the ID for typos, or scan the QR code shown on the other device under Syncthing → Actions → Show ID."),
                technicalDetails: rawMessage
            )
        }

        if normalized.contains("device already exists") {
            return SyncUserError(
                category: .config,
                title: L10n.tr("Device Already Added"),
                message: L10n.tr("This device is already in your device list."),
                remediation: L10n.tr("No action needed — the device is already set up. If it does not connect, check that both devices are online."),
                technicalDetails: rawMessage
            )
        }

        // Matches "cannot add own device ID" only — the bridge's separate
        // "cannot rename own device" must not get add-flow guidance.
        if normalized.contains("cannot add own device") {
            return SyncUserError(
                category: .config,
                title: L10n.tr("This Is Your Own Device ID"),
                message: L10n.tr("You entered or scanned this device's own ID — a device cannot add itself."),
                remediation: L10n.tr("On the other device, open Syncthing → Actions → Show ID and enter or scan that ID here."),
                technicalDetails: rawMessage
            )
        }

        if isValidationError(normalized) {
            return SyncUserError(
                category: .validation,
                title: L10n.tr("Invalid Input"),
                message: L10n.tr("Some entered data is invalid or incomplete."),
                remediation: L10n.tr("Review the value and try again."),
                technicalDetails: rawMessage
            )
        }

        if isConfigError(normalized) {
            return SyncUserError(
                category: .config,
                title: L10n.tr("Configuration Error"),
                message: L10n.tr("VaultSync found a configuration problem."),
                remediation: L10n.tr("Review the affected device/folder setup in the app and retry."),
                technicalDetails: rawMessage
            )
        }

        return SyncUserError(
            category: .unknown,
            title: fallbackTitle,
            message: L10n.tr("VaultSync reported an unexpected error."),
            remediation: L10n.tr("Retry the action. If it keeps failing, restart the app and check Settings diagnostics."),
            technicalDetails: rawMessage
        )
    }

    static func from(error: any Error, fallbackTitle: String = L10n.tr("Sync Error")) -> SyncUserError {
        from(rawMessage: error.localizedDescription, fallbackTitle: fallbackTitle)
    }

    /// A rescan the engine refused for one vault, in the words of that
    /// vault's own card when the card names what was found in the vault's
    /// place: a copy (#315) or a folder that overlaps another vault's (#330).
    /// The engine refuses such a vault with "folder path missing", which reads
    /// as Folder Path Missing — move the folder back or remove the vault —
    /// beside a card that says not to combine it with a copy (#374). Any
    /// other refusal is mapped by its text.
    static func forRefusedRescan(rawMessage: String, vaultCard: SyncUserError?) -> SyncUserError {
        if let vaultCard,
           vaultCard.category == .folderIsACopy || vaultCard.category == .folderOverlapsAnotherFolder {
            return vaultCard
        }
        return from(rawMessage: rawMessage, fallbackTitle: L10n.tr("Rescan Failed"))
    }

    /// A folder's error in the words of its card. The engine's path of the
    /// folder is not part of it: it is the app container's path with its
    /// ID, which nobody finds in Files, and it lands in every screenshot of
    /// the card (#378). The vault page's Location row names the place the
    /// way Files does, with the full path below it.
    static func fromFolderStatus(
        reason: String?,
        message: String?
    ) -> SyncUserError {
        let normalizedReason = (reason ?? "").lowercased()
        let detail = message ?? L10n.tr("Folder is currently in an error state.")

        // The engine's refusals by the record of the folder's directory
        // (#329): another folder in the vault's place, or a check that could
        // not be made. Before the message is read for anything else: a
        // failed read can carry any words.
        switch normalizedReason {
        case "folder_not_its_directory":
            return folderNotItsDirectory()
        case "folder_directory_unchecked":
            return folderUnchecked(detail: detail)
        default:
            break
        }

        // The bridge classifies marker loss as "unknown_error", so it has to
        // be matched on the message — before the reason switch, or the raw
        // English engine text becomes the user-facing message (#65).
        if detail.lowercased().contains("marker missing") {
            return folderMarkerMissing(detail: detail)
        }

        switch normalizedReason {
        case "permission_denied":
            return SyncUserError(
                category: .permission,
                title: L10n.tr("Folder Permission Error"),
                message: L10n.tr("VaultSync cannot access this folder."),
                remediation: L10n.tr("Pull to refresh on the Sync tab. If VaultSync then says that Obsidian access expired, tap Reconnect Obsidian Folder and select the same folder again. Otherwise check that the vault's folder opens in the Files app."),
                technicalDetails: detail
            )
        case "folder_path_missing":
            return folderPathMissing(detail: detail)
        case "folder_not_found":
            return SyncUserError(
                category: .config,
                title: L10n.tr("Folder Not Configured"),
                message: L10n.tr("Syncthing no longer has this folder configured."),
                remediation: L10n.tr("Remove and re-share the folder from your desktop device."),
                technicalDetails: detail
            )
        default:
            return SyncUserError(
                category: .config,
                title: L10n.tr("Folder Sync Error"),
                message: detail,
                remediation: L10n.tr("Check folder sharing, connectivity, and permissions, then retry."),
                technicalDetails: detail
            )
        }
    }

    /// Syncthing's marker-missing error means the folder was moved, renamed,
    /// replaced, or deleted outside the app while still configured to sync.
    /// Doctrine-002 mapping: explain, stay stopped, let the user act — a
    /// rescan cannot recreate the marker (Syncthing refuses to scan without
    /// it, by design), and recreating or re-pointing anything automatically
    /// risks propagating the loss to every peer (safety rule 3).
    /// The way on for a vault whose folder was moved, deleted or replaced —
    /// one text for both cards, so they cannot drift apart (#308). The card
    /// names no path (#378), and the Sync tab shows no Location row, so the
    /// text says where the original place is shown.
    static var vaultFolderGoneRemediation: String {
        L10n.tr("If you moved or renamed the folder, move it back to its original place. That place is shown under Location on the vault's page. If it is gone, remove this vault on this iPhone and accept the vault again under Pending Shares once it shows there. VaultSync never moves, recreates, or deletes folders on its own.")
    }

    /// A vault whose folder's directory is gone: one text for its card and
    /// for a refused rescan of it.
    private static func folderPathMissing(detail: String) -> SyncUserError {
        SyncUserError(
            category: .config,
            title: L10n.tr("Folder Path Missing"),
            message: L10n.tr("The folder path no longer exists."),
            // Never "recreate the folder": one recreated at its old place
            // from a copy is taken for the vault (#329), and combining
            // with a copy can send older notes out as newer (#308).
            remediation: vaultFolderGoneRemediation,
            technicalDetails: detail
        )
    }

    private static func folderMarkerMissing(detail: String) -> SyncUserError {
        SyncUserError(
            category: .folderMarkerMissing,
            title: L10n.tr("Vault Folder Was Moved or Deleted"),
            message: L10n.tr("VaultSync can no longer verify that this folder still holds this vault's data — the folder was likely moved, renamed, replaced, or deleted outside VaultSync. Syncing has stopped to protect your notes."),
            remediation: vaultFolderGoneRemediation,
            technicalDetails: detail
        )
    }

    static func relayProvisionFailed(reason: String) -> SyncUserError {
        let normalized = reason.lowercased()
        if isRelayConnectivityError(normalized) {
            return SyncUserError(
                category: .relayUnreachable,
                title: L10n.tr("Relay Unreachable"),
                message: L10n.tr("Cloud Relay provisioning could not contact the relay backend."),
                remediation: L10n.tr("Check internet connectivity and retry provisioning."),
                technicalDetails: reason
            )
        }
        if normalized.contains("429") || normalized.contains("rate") {
            return SyncUserError(
                category: .relayProvision,
                title: L10n.tr("Relay Rate Limited"),
                message: L10n.tr("Cloud Relay provisioning is temporarily rate limited."),
                remediation: L10n.tr("Wait a moment and retry."),
                technicalDetails: reason
            )
        }
        return SyncUserError(
            category: .relayProvision,
            title: L10n.tr("Relay Provisioning Failed"),
            message: L10n.tr("Cloud Relay provisioning did not complete."),
            remediation: L10n.tr("Retry provisioning from Settings. If this persists, verify subscription status."),
            technicalDetails: reason
        )
    }

    static func apnsRegistrationFailed(reason: String) -> SyncUserError {
        SyncUserError(
            category: .permission,
            title: L10n.tr("Push Registration Failed"),
            message: L10n.tr("iOS did not provide a push token required for Cloud Relay wake-ups."),
            remediation: L10n.tr("Notification permission is not required for this. Check that the iPhone is online and signed in to an Apple Account, then reopen the app so push registration can retry."),
            technicalDetails: reason
        )
    }

    // MARK: - Troubleshooting URL Routing

    private static let troubleshootingBaseURL = "https://github.com/psimaker/vaultsync/blob/main/docs/troubleshooting.md"

    /// Map an error to its most relevant troubleshooting documentation anchor.
    static func troubleshootingURL(for error: SyncUserError) -> URL? {
        let details = "\(error.message) \(error.remediation) \(error.technicalDetails ?? "")".lowercased()
        let anchor: String
        switch error.category {
        case .syncthingNotRunning:
            anchor = "syncthing-not-running"
        case .relayUnreachable, .relayProvision, .network:
            anchor = "relay-unreachable"
        case .auth:
            anchor = "wrong-syncthing-api-key-in-notify"
        case .permission, .fileAccess:
            if details.contains("apns") || details.contains("notification") || details.contains("push") {
                anchor = "apns-not-registered"
            } else {
                anchor = "bookmark-access-expired"
            }
        case .folderMarkerMissing:
            anchor = "vault-folder-was-moved-or-deleted"
        case .folderIsACopy:
            anchor = folderIsACopyAnchor
        case .folderNotItsDirectory:
            anchor = folderNotItsDirectoryAnchor
        case .folderUnchecked:
            anchor = folderUncheckedAnchor
        case .folderOverlapsAnotherFolder:
            anchor = folderOverlapsAnotherFolderAnchor
        case .config, .validation:
            // A missing folder is routed by its title, not by words in its
            // text: its way on names Pending Shares (#308).
            if error.title == L10n.tr("Folder Path Missing") {
                anchor = "vault-folder-was-moved-or-deleted"
            } else if details.contains("pending") || details.contains("share") {
                anchor = "no-pending-shares-appear"
            } else if details.contains("background") {
                anchor = "background-sync-not-working"
            } else {
                anchor = "obsidian-folder-not-found"
            }
        case .unknown:
            anchor = "background-sync-not-working"
        }
        return URL(string: "\(troubleshootingBaseURL)#\(anchor)")
    }

    /// Convenience: map a raw error string to a troubleshooting URL.
    static func troubleshootingURL(forRawError rawError: String) -> URL? {
        troubleshootingURL(for: from(rawMessage: rawError))
    }

    /// Direct anchor-based troubleshooting URL for callers that already know the target section.
    static func troubleshootingURL(anchor: String) -> URL? {
        URL(string: "\(troubleshootingBaseURL)#\(anchor)")
    }

    // MARK: - Error Classification

    private static func isNetworkError(_ normalized: String) -> Bool {
        normalized.contains("network")
            || normalized.contains("connection refused")
            || normalized.contains("timed out")
            || normalized.contains("timeout")
            || normalized.contains("offline")
            || normalized.contains("host down")
            || normalized.contains("dns")
            || normalized.contains("unreachable")
    }

    private static func isRelayConnectivityError(_ normalized: String) -> Bool {
        normalized.contains("relay")
            && (normalized.contains("network")
                || normalized.contains("unreachable")
                || normalized.contains("timed out")
                || normalized.contains("timeout")
                || normalized.contains("connection refused"))
    }

    private static func isAuthError(_ normalized: String) -> Bool {
        normalized.contains("certificate")
            || normalized.contains("x509")
            || normalized.contains("tls")
            || normalized.contains("unauthorized")
            || normalized.contains("forbidden")
            || normalized.contains("authentication")
    }

    private static func isPermissionError(_ normalized: String) -> Bool {
        normalized.contains("permission denied")
            || normalized.contains("operation not permitted")
            || normalized.contains("access denied")
            || normalized.contains("not authorized")
            || normalized.contains("security scoped")
    }

    private static func isValidationError(_ normalized: String) -> Bool {
        normalized.contains("invalid input")
            || normalized.contains("invalid value")
            || normalized.contains("invalid format")
            || normalized.contains("is required")
            || normalized.contains("field required")
            || normalized.contains("must be")
    }

    private static func isConfigError(_ normalized: String) -> Bool {
        normalized.contains("already exists")
            || normalized.contains("cannot add own")
            || normalized.contains("folder not found")
            || normalized.contains("path")
            || normalized.contains("config")
    }
}
