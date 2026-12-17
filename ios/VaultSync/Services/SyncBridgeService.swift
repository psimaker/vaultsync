import Foundation
import SyncBridge

/// Swift wrapper around the gomobile-generated Go bridge.
/// Provides a clean Swift API for all bridge functions.
struct SyncBridgeService {
    struct FolderStatusPayload: Codable {
        let state: String
        let stateChanged: String
        let completionPct: Double
        let globalBytes: Int64
        let globalFiles: Int
        let localBytes: Int64
        let localFiles: Int
        let needBytes: Int64
        let needFiles: Int
        let inProgressBytes: Int64
        let errorReason: String?
        let errorMessage: String?
        let errorPath: String?
        let errorChanged: String?
    }

    // MARK: - Phase 1: Basic bridge info

    /// Verify the bridge is loaded and callable.
    static func ping() -> String {
        BridgePing()
    }

    /// Go runtime version used to build the bridge.
    static func goVersion() -> String {
        BridgeVersion()
    }

    /// Architecture the bridge was compiled for.
    static func arch() -> String {
        BridgeArch()
    }

    /// Version of the embedded Syncthing library.
    static func syncthingVersion() -> String {
        BridgeSyncthingVersion()
    }

    // MARK: - Phase 3: Syncthing lifecycle

    /// Start the embedded Syncthing instance.
    /// - Parameter configDir: Base directory for config, certs, and database.
    /// - Returns: nil on success, error message on failure.
    static func startSyncthing(configDir: String) -> String? {
        // A rescan asked of an earlier engine may never return (#635).
        FolderRescans.shared.engineStopped()
        let result = BridgeStartSyncthing(configDir)
        return result.isEmpty ? nil : result
    }

    /// Stop the running Syncthing instance.
    /// - Returns: nil on success, or the bridge's error text when the stop
    ///   overran its deadline (#181). The engine then finishes stopping in the
    ///   background and the bridge refuses a new start until it has.
    @discardableResult
    static func stopSyncthing() -> String? {
        let result = BridgeStopSyncthing()
        // A rescan of the stopped engine may never return: answer it now (#635).
        FolderRescans.shared.engineStopped()
        return result.isEmpty ? nil : result
    }

    /// Whether Syncthing is currently running — an engine was started and
    /// its supervisor has not exited (#181).
    static func isRunning() -> Bool {
        BridgeIsRunning()
    }

    /// Why the engine stopped on its own, for the "stopped unexpectedly"
    /// error (#181). Nil while it runs, after a stop through the bridge, and
    /// once a new start has begun. May carry upstream error text with paths —
    /// log it as private.
    static func engineExitReason() -> String? {
        let result = BridgeEngineExitReason()
        return result.isEmpty ? nil : result
    }

    /// This device's ID in canonical format (e.g. XXXXXXX-XXXXXXX-...).
    static func deviceID() -> String {
        BridgeDeviceID()
    }

    // MARK: - Phase 3: Device management

    /// Add a peer device.
    /// - Returns: nil on success, error message on failure.
    static func addDevice(deviceID: String, name: String) -> String? {
        let result = BridgeAddDevice(deviceID, name)
        return result.isEmpty ? nil : result
    }

    /// Remove a peer device.
    /// - Returns: nil on success, error message on failure.
    static func removeDevice(deviceID: String) -> String? {
        let result = BridgeRemoveDevice(deviceID)
        return result.isEmpty ? nil : result
    }

    /// Get all configured devices as JSON.
    static func getDevicesJSON() -> String {
        BridgeGetDevicesJSON()
    }

    // MARK: - Phase 3: Status & events

    /// Get events since the given event ID as JSON.
    static func getEventsSince(lastID: Int) -> String {
        BridgeGetEventsSince(lastID)
    }

    /// Monotonic identifier for the currently running in-process event stream.
    /// A value of zero means the bridge is stopped. Diagnostic checks use this
    /// only to reject cursors from an engine that restarted mid-check.
    static func eventStreamGeneration() -> Int64 {
        BridgeEventStreamGeneration()
    }

    /// Bridge events use RFC 3339 with nanoseconds when available. Accept the
    /// older second-precision shape as well so an app/bridge rollback remains
    /// readable during development and staged upgrades.
    static func parseBridgeTimestamp(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) {
            return date
        }
        let seconds = ISO8601DateFormatter()
        seconds.formatOptions = [.withInternetDateTime]
        return seconds.date(from: value)
    }

    // MARK: - Phase 4: Folder management

    /// Add a new folder with SendReceive type.
    /// - Returns: nil on success, error message on failure.
    static func addFolder(id: String, label: String, path: String) -> String? {
        let result = BridgeAddFolder(id, label, path)
        return result.isEmpty ? nil : result
    }

    /// Remove a folder by ID.
    /// - Returns: nil on success, error message on failure.
    static func removeFolder(id: String) -> String? {
        let result = BridgeRemoveFolder(id)
        return result.isEmpty ? nil : result
    }

    /// Get all configured folders as JSON.
    static func getFoldersJSON() -> String {
        BridgeGetFoldersJSON()
    }

    /// Rewrite a folder's on-disk path IN PLACE, preserving its devices, label,
    /// ignore patterns, and index database (Syncthing restarts the folder runner
    /// at the new path without re-hashing or re-downloading). The bridge moves
    /// a folder only when its own directory is gone and the target carries
    /// the folder's marker — and, where the bridge recorded which directory
    /// the folder synced in, is that directory and not a copy of it (#315,
    /// decision 063).
    /// - Returns: nil on success (incl. a no-op when unchanged), error message on failure.
    static func setFolderPath(folderID: String, path: String) -> String? {
        let result = BridgeSetFolderPath(folderID, path)
        return result.isEmpty ? nil : result
    }

    /// Let the bridge write down, for every folder whose directory is there
    /// with its marker, which directory the folder syncs in — what a copy is
    /// told from later (#315, decision 063). Reads the file system at each
    /// folder's path: call it off the main actor.
    static func noteFolderStorage() {
        BridgeNoteFolderStorage()
    }

    /// The refusal `setFolderPath` returns for a directory that carries the
    /// folder's marker but is not the directory the folder synced in — a
    /// copy of it (#315). Read from the bridge, so the two cannot drift
    /// apart.
    static var folderStorageMismatchError: String {
        BridgeFolderStorageMismatchError()
    }

    /// The refusal `setFolderPath` returns for a path that another folder
    /// syncs, or that lies inside or around one: two folders never overlap
    /// (#330, decision 082). Read from the bridge, like the one above.
    static var folderPathOverlapError: String {
        BridgeFolderPathOverlapError()
    }

    /// What `removeFolder` answers for a removal the engine has not
    /// confirmed within the bridge's wait: it may still land (#343). Read
    /// from the bridge, so the two cannot drift apart.
    static var folderRemovalNotConfirmedError: String {
        BridgeFolderRemovalNotConfirmedError()
    }

    /// What `acceptPendingFolder` answers for an accept the engine has not
    /// confirmed within the bridge's wait, and for every further accept of
    /// that share until it has: it may still land, and no second accept of
    /// it is queued (#341). Read from the bridge, so the two cannot drift
    /// apart.
    static var folderAcceptNotConfirmedError: String {
        BridgeFolderAcceptNotConfirmedError()
    }

    /// Whether an accept of the share answered with
    /// `folderAcceptNotConfirmedError` is still queued in the engine (#341).
    /// Takes no engine lock and never waits, so the poll asks it freely.
    static func acceptInFlight(folderID: String) -> Bool {
        BridgeAcceptInFlight(folderID)
    }

    /// What `removeFolder` answers for a folder that is not configured —
    /// also once a removal the engine had not confirmed has landed (#343).
    /// Read from the bridge, so the two cannot drift apart.
    static var folderNotFoundError: String {
        BridgeFolderNotFoundError()
    }

    /// Pause or resume a configured folder. A paused folder is neither scanned
    /// nor exchanged with peers — the non-destructive way to halt a folder that
    /// shares a local path with another and is merging into it (issue #45).
    /// Nothing on disk changes, so it is fully reversible by the user.
    /// - Returns: nil on success (incl. a no-op when already in that state), error message on failure.
    static func setFolderPaused(folderID: String, paused: Bool) -> String? {
        let result = BridgeSetFolderPaused(folderID, paused)
        return result.isEmpty ? nil : result
    }

    /// Share a folder with a peer device.
    /// - Returns: nil on success, error message on failure.
    static func shareFolderWithDevice(folderID: String, deviceID: String) -> String? {
        let result = BridgeShareFolderWithDevice(folderID, deviceID)
        return result.isEmpty ? nil : result
    }

    /// Remove a device from a folder's share list.
    /// - Returns: nil on success, error message on failure.
    static func unshareFolderFromDevice(folderID: String, deviceID: String) -> String? {
        let result = BridgeUnshareFolderFromDevice(folderID, deviceID)
        return result.isEmpty ? nil : result
    }

    // MARK: - Phase 4: Folder status & ignores

    /// Get the sync status of a folder as JSON.
    static func getFolderStatusJSON(folderID: String) -> String {
        BridgeGetFolderStatusJSON(folderID)
    }

    /// Get the sync status of a folder decoded into a typed payload.
    static func getFolderStatus(folderID: String) -> FolderStatusPayload? {
        let json = BridgeGetFolderStatusJSON(folderID)
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(FolderStatusPayload.self, from: data)
    }

    /// Get .stignore lines for a folder as JSON array.
    static func getFolderIgnores(folderID: String) -> String {
        BridgeGetFolderIgnores(folderID)
    }

    /// Read-only D024 preflight for one exact authenticated namespace slot.
    /// The Go bridge validates fixed lowercase-base32 components, existing
    /// descriptor targets, Syncthing's real ignore matcher, and absence of all
    /// three operation artifacts. It never creates or changes configuration.
    static func diagnosticsUploadPathAvailable(
        folderID: String,
        installationComponent: String,
        operationComponent: String
    ) -> Bool {
        BridgeDiagnosticsUploadPathAvailable(folderID, installationComponent, operationComponent)
    }

    static func diagnosticsUploadPathAllowed(
        folderID: String,
        installationComponent: String,
        operationComponent: String
    ) -> Bool {
        BridgeDiagnosticsUploadPathAllowed(folderID, installationComponent, operationComponent)
    }

    /// Set .stignore lines for a folder. ignoresJSON is a JSON array of strings.
    /// - Returns: nil on success, error message on failure.
    static func setFolderIgnores(folderID: String, ignoresJSON: String) -> String? {
        let result = BridgeSetFolderIgnores(folderID, ignoresJSON)
        return result.isEmpty ? nil : result
    }

    /// Merge default ignore patterns into a folder's .stignore safely: adds only
    /// missing lines, preserves existing custom lines, and never overwrites when
    /// the current .stignore cannot be read (transient error). defaultsJSON is a
    /// JSON array of strings.
    /// - Returns: nil on success (incl. the no-op when all present), error message on failure.
    static func ensureDefaultIgnores(folderID: String, defaultsJSON: String) -> String? {
        let result = BridgeEnsureDefaultIgnores(folderID, defaultsJSON)
        return result.isEmpty ? nil : result
    }

    /// Trigger a rescan of all files in a folder.
    /// - Returns: nil on success, error message on failure.
    static func rescanFolder(folderID: String) -> String? {
        let result = BridgeRescanFolder(folderID)
        return result.isEmpty ? nil : result
    }

    /// Scan a folder for known heavy directories (.git, .copilot-index, etc.).
    /// Returns a JSON envelope; decode with `DetectedScan`.
    static func scanFolderForKnownPatterns(folderID: String) -> String {
        BridgeScanFolderForKnownPatterns(folderID)
    }

    // MARK: - Phase 6: Conflict management

    /// Get all conflict files in a folder as JSON.
    static func getConflictFilesJSON(folderID: String) -> String {
        BridgeGetConflictFilesJSON(folderID)
    }

    /// Outcome of a bounded conflict-file read (#184).
    enum ConflictFileRead: Equatable, Sendable {
        case content(String)
        /// The file exceeds the bridge's read bound (`maxReadFileBytes`);
        /// nothing was read. The app shows it as too large to compare.
        case tooLarge(bytes: Int64)
        /// Nothing is at the path: the bridge's `readNotFoundAnswer` (#604).
        case missing
        case failed(String)
    }

    /// The read's whole answer for a path where nothing is (#604). Only this
    /// answer reads as `.missing`; an error's text never does.
    static let readNotFoundAnswer = "error:not found"
    static let readNotFoundMessage = "not found"

    /// The bridge's refusals of a conflict action whose note is not in the
    /// state the action needs (#604, decision 106). Compared as whole texts;
    /// a real-engine suite holds each one against the bridge.
    static let conflictNoteMissingRefusal = "original file not found"
    static let conflictNoteExistsRefusal = "original file exists"
    static let conflictNoteNotRegularRefusal = "original file is not a regular file"

    /// The skip's refusals of its filter lines (decision 108): nothing removed,
    /// nothing written or the lines taken out again. Compared as whole texts; a
    /// real-engine suite holds each against the bridge.
    static let skipFilterNameRefusal = "the note's name cannot be written as a filter"
    static let skipFilterParseRefusal = "the filters do not load with the skip's lines"
    static let skipFilterKeepsRefusal = "an earlier filter keeps the note or a copy syncing"
    static let skipFilterWiderRefusal = "the skip's lines would filter other files too"
    static let skipFilterNotInForceRefusal = "the skip's filters are not confirmed in force"

    /// A refusal that changed nothing: for the note's state (#604), or, for
    /// the skip only, for its filter lines (#617). Only the bridge's whole
    /// texts count, never a part of one.
    enum ConflictRefusal: Equatable, Sendable {
        case noteMissing
        case noteExists
        case noteNotRegular
        /// No filter line names the note exactly.
        case filterCannotNameNote
        /// The filters with the skip's lines do not load.
        case filtersDoNotLoad
        /// An earlier line keeps the note or a copy syncing.
        case filterKeepsNote
        /// The lines would filter other files too.
        case filterTooWide
        /// The vault is paused, or the lines could not be confirmed in force
        /// before the copies would go.
        case filterNotConfirmed

        init?(bridgeAnswer: String) {
            switch bridgeAnswer {
            case conflictNoteMissingRefusal: self = .noteMissing
            case conflictNoteExistsRefusal: self = .noteExists
            case conflictNoteNotRegularRefusal: self = .noteNotRegular
            case skipFilterNameRefusal: self = .filterCannotNameNote
            case skipFilterParseRefusal: self = .filtersDoNotLoad
            case skipFilterKeepsRefusal: self = .filterKeepsNote
            case skipFilterWiderRefusal: self = .filterTooWide
            case skipFilterNotInForceRefusal: self = .filterNotConfirmed
            default: return nil
            }
        }
    }

    /// Read a text file's content within a folder. relPath is relative to the
    /// folder root. Bounded by `maxReadFileBytes()` on the Go side (#184).
    static func readFileContent(folderID: String, relPath: String) -> ConflictFileRead {
        parseConflictFileRead(BridgeReadFileContent(folderID, relPath))
    }

    /// The Go bridge's read bound in bytes — the app renders the same limit
    /// it enforces (#184, decision 041).
    static func maxReadFileBytes() -> Int64 {
        BridgeMaxReadFileBytes()
    }

    /// Pure decoder of the bridge's read protocol: the content, or an `error:`
    /// line where `too large:<bytes>` is the bound refusal (#184).
    static func parseConflictFileRead(_ raw: String) -> ConflictFileRead {
        if raw == readNotFoundAnswer { return .missing }
        let errorPrefix = "error:"
        guard raw.hasPrefix(errorPrefix) else { return .content(raw) }
        let message = String(raw.dropFirst(errorPrefix.count))
        let marker = "too large:"
        if message.hasPrefix(marker), let bytes = Int64(message.dropFirst(marker.count)) {
            return .tooLarge(bytes: bytes)
        }
        return .failed(message)
    }

    /// Resolve a sync conflict. If keepConflict is true, the conflict version replaces the original.
    /// - Returns: nil on success, error message on failure.
    static func resolveConflict(folderID: String, conflictFileName: String, keepConflict: Bool) -> String? {
        let result = BridgeResolveConflict(folderID, conflictFileName, keepConflict)
        return result.isEmpty ? nil : result
    }

    /// Give a conflict copy whose note no longer exists the note's name,
    /// never replacing anything there (#604). nil on success.
    static func restoreNoteFromConflictCopy(folderID: String, conflictFileName: String) -> String? {
        let result = BridgeRestoreNoteFromConflictCopy(folderID, conflictFileName)
        return result.isEmpty ? nil : result
    }

    /// Delete a conflict copy, only while its note does not exist (#604).
    /// nil on success.
    static func deleteConflictCopyOfMissingNote(folderID: String, conflictFileName: String) -> String? {
        let result = BridgeDeleteConflictCopyOfMissingNote(folderID, conflictFileName)
        return result.isEmpty ? nil : result
    }

    /// Keep both versions by renaming the conflict file to a non-conflict name.
    /// - Returns: nil on success, error message on failure.
    static func keepBothConflict(folderID: String, conflictFileName: String) -> String? {
        let result = BridgeKeepBothConflict(folderID, conflictFileName)
        return result.isEmpty ? nil : result
    }

    /// "Always skip on this iPhone", first step: the bridge checks the note's
    /// two filter lines and adds them to `.stignore` (#604, #617). Returns the
    /// lines it added, which the second step takes, and the error, if any.
    static func skipFileWriteFilters(folderID: String, originalPath: String) -> (added: [String], error: String?) {
        let raw = BridgeSkipFileWriteFilters(folderID, originalPath)
        struct Payload: Decodable {
            let added: [String]
            let error: String
        }
        guard let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Payload.self, from: data) else {
            return ([], "unparseable bridge response")
        }
        return (decoded.added, decoded.error.isEmpty ? nil : decoded.error)
    }

    /// Second step: the bridge removes the note's conflict copies once a scan
    /// loaded the lines, or removes nothing and takes `added` out again
    /// (#617, decision 108). Returns the copies removed and the error.
    static func skipFileRemoveConflictCopies(folderID: String, originalPath: String, added: [String]) -> (removed: Int, error: String?) {
        guard let addedData = try? JSONEncoder().encode(added),
              let addedJSON = String(data: addedData, encoding: .utf8) else {
            return (0, "unencodable filter lines")
        }
        let raw = BridgeSkipFileRemoveConflictCopies(folderID, originalPath, addedJSON)
        struct Payload: Decodable {
            let removed: Int
            let error: String
        }
        guard let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Payload.self, from: data) else {
            return (0, "unparseable bridge response")
        }
        return (decoded.removed, decoded.error.isEmpty ? nil : decoded.error)
    }

    /// The start of the skip's answer when it could not read the filters; it
    /// then wrote nothing.
    static let skipFiltersUnreadablePrefix = "read .stignore:"

    /// The note's path and the second line, when `line` is byte for byte the
    /// first of the two lines the skip writes (#617); nil for every other
    /// line. The bridge decides; it reads nothing and takes no lock.
    static func skipFilterPair(forLine line: String) -> SkipFilterPair? {
        let raw = BridgeSkipFilterPairForLine(line)
        guard !raw.isEmpty else { return nil }
        struct Payload: Decodable {
            let path: String
            let copies: String
        }
        guard let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Payload.self, from: data) else {
            return nil
        }
        return SkipFilterPair(path: decoded.path, copiesLine: decoded.copies)
    }

    /// Legacy gomobile compatibility entry point. Automatic state-conflict
    /// mutation was retired in #145; the Go bridge now leaves every file
    /// untouched and returns zero resolved copies. Keep this signature stable
    /// until the generated bridge contract can be removed independently.
    static func autoResolveStateConflicts(folderID: String) -> (resolved: Int, error: String?) {
        let raw = BridgeAutoResolveStateConflicts(folderID)
        struct Payload: Decodable {
            let resolved: Int
            let error: String
        }
        guard let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Payload.self, from: data) else {
            return (0, "unparseable bridge response")
        }
        return (decoded.resolved, decoded.error.isEmpty ? nil : decoded.error)
    }

    // MARK: - Pending folder shares

    /// Get all pending folder offers from remote devices as JSON.
    static func getPendingFoldersJSON() -> String {
        BridgeGetPendingFoldersJSON()
    }

    /// Accept a pending folder offer by creating it locally and sharing with offering devices.
    /// `consentedPath`: after a yes to the merge question, that question's path; else a
    /// recorded target's own path; else nil. Without it the check in the bridge refuses
    /// a target that holds content (#54), and with it any other path (#552).
    /// `root` is the folder the user gave VaultSync access to; the check in the
    /// bridge accepts only into a direct subfolder of it (#270).
    /// - Returns: nil on success, error message on failure.
    static func acceptPendingFolder(folderID: String, label: String, path: String, root: String, consentedPath: String?) -> String? {
        let result = BridgeAcceptPendingFolder(folderID, label, path, root, consentedPath ?? "")
        return result.isEmpty ? nil : result
    }

    /// A vault's label without what hides: the rule of the Hub, the desktop
    /// agent and the pairing client (#320, decision 089).
    static func cleanLabel(_ label: String) -> String {
        BridgeCleanLabel(label)
    }

    /// The name of a folder made from a cleaned label, cut to at most 143
    /// bytes between two characters (#320, decision 089 point 8).
    static func cutFolderName(_ name: String) -> String {
        BridgeCutFolderName(name)
    }

    // MARK: - Hub pairing (#174, decision 045)
    //
    // The Go bridge runs the pairing protocol with the vaultsync-hub CLI's own
    // client, SPAKE2 and word list. Every call blocks on the network (except
    // the two pure rules) — call them off the main actor. One flow at a time:
    // `hubPairingBegin` ends any older flow, and every call names its flow.
    // Nothing here accepts a share; the Hub's share arrives as a pending
    // folder and goes through the app's accept flow (decisions 001/007/008).

    /// The canonical form of a typed code (TULIP-ANCHOR-42), or nil when it
    /// cannot be a code — the CLI's normalization, word list included.
    static func hubPairingNormalizeCode(_ raw: String) -> String? {
        let code = BridgeHubPairingNormalizeCode(raw)
        return code.isEmpty ? nil : code
    }

    /// Validates a Hub address from a QR code or link: ip:port on the local
    /// network, or a failure of kind `.notLocal` / `.badAddress`.
    static func hubPairingCheckAddress(_ raw: String) -> Result<String, HubPairingFailure> {
        HubPairingEnvelope.decode(BridgeHubPairingCheckAddress(raw), as: HubAddressPayload.self).map(\.address)
    }

    /// Starts a pairing flow and returns its ID; any older flow ends.
    static func hubPairingBegin() -> String {
        BridgeHubPairingBegin()
    }

    /// Ends the flow if it is still the current one, aborting its call in
    /// flight. Cannot undo what the Hub already did.
    static func hubPairingEnd(flow: String) {
        BridgeHubPairingEnd(flow)
    }

    /// Broadcasts the discovery probe and collects answers (blocks up to
    /// `waitMillis`).
    static func hubPairingDiscover(flow: String, waitMillis: Int) -> Result<[HubCandidate], HubPairingFailure> {
        HubPairingEnvelope.decode(BridgeHubPairingDiscover(flow, waitMillis), as: HubDiscoveryPayload.self).map(\.hubs)
    }

    /// Runs the code exchange with the Hub at `address` (blocks).
    static func hubPairingHandshake(flow: String, address: String, code: String) -> Result<HubHello, HubPairingFailure> {
        HubPairingEnvelope.decode(BridgeHubPairingHandshake(flow, address, code), as: HubHello.self)
    }

    /// Adds the flow's Hub as a device here (unless it is one), registers this
    /// iPhone on the Hub and asks it to share `vaultID` (blocks).
    static func hubPairingProvision(flow: String, vaultID: String, deviceName: String) -> Result<HubVault, HubPairingFailure> {
        HubPairingEnvelope.decode(BridgeHubPairingProvision(flow, vaultID, deviceName), as: HubProvisionPayload.self).map(\.provisioned)
    }

    /// Registers this iPhone with the flow's Hub without asking for a vault
    /// (and adds the Hub as a device here unless it is one) — for a Hub whose
    /// vaults are all on this iPhone already (blocks).
    static func hubPairingRegister(flow: String, deviceName: String) -> Result<Void, HubPairingFailure> {
        HubPairingEnvelope.decode(BridgeHubPairingProvision(flow, "", deviceName), as: HubRegistrationPayload.self).map { _ in () }
    }

    // MARK: - Phase 6: Device rename

    /// Rename a peer device.
    /// - Returns: nil on success, error message on failure.
    static func renameDevice(deviceID: String, newName: String) -> String? {
        let result = BridgeRenameDevice(deviceID, newName)
        return result.isEmpty ? nil : result
    }
}
