import Foundation
import Observation
import WidgetKit
import os

enum WidgetSnapshotStore {
    static let appGroupSuiteName = "group.eu.vaultsync.shared"
    static let snapshotDefaultsKey = "vaultsync.widget.snapshot"
    static let widgetKind = "VaultSyncWidget"

    struct Snapshot: Codable, Equatable, Sendable {
        let lastSyncTime: String
        let lastSyncDuration: Double
        let status: String
        let filesSynced: Int
        let folderCount: Int
    }

    static func write(snapshot: Snapshot) {
        guard let defaults = UserDefaults(suiteName: appGroupSuiteName),
              let data = try? JSONEncoder().encode(snapshot),
              let json = String(data: data, encoding: .utf8) else {
            return
        }

        defaults.set(json, forKey: snapshotDefaultsKey)
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }

    /// Read back the last persisted snapshot (app side). The background
    /// completion write carries values forward from it that a finished run
    /// cannot re-read honestly (#76 follow-up): the bridge reports an empty
    /// folder list once stopped, and a failed run has no sync completion of
    /// its own to stamp.
    static func read() -> Snapshot? {
        guard let defaults = UserDefaults(suiteName: appGroupSuiteName),
              let json = defaults.string(forKey: snapshotDefaultsKey),
              let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    /// Issue-severity floor persisted for the background completion write
    /// (#76). The foreground manager derives it from the same issue list the
    /// header and widget render (decision 012); `BackgroundSyncService
    /// .completeSync` — a static context with no manager and usually a
    /// stopped bridge — reads it so a successful background run cannot
    /// overwrite an honest attention snapshot with a green idle. Only issue
    /// kinds a background sync cannot resolve on its own are recorded (see
    /// `SyncthingManager.durableIssueFloor`).
    enum IssueFloor: String, Sendable {
        case none
        case warning
        case critical

        /// Decode the persisted floor. Absent reads as `.none` (fresh install
        /// or first run after update — matches the pre-#76 behavior until the
        /// foreground writes one); an unknown value maps to `.warning`, never
        /// silently to `.none` — same doctrine as `SyncStatus.fromWire`.
        static func decode(_ raw: String?) -> IssueFloor {
            guard let raw else { return .none }
            return IssueFloor(rawValue: raw) ?? .warning
        }
    }

    static let issueFloorDefaultsKey = "vaultsync.widget.issue-floor"

    static func writeIssueFloor(_ floor: IssueFloor) {
        UserDefaults(suiteName: appGroupSuiteName)?.set(floor.rawValue, forKey: issueFloorDefaultsKey)
    }

    static func readIssueFloor() -> IssueFloor {
        IssueFloor.decode(
            UserDefaults(suiteName: appGroupSuiteName)?.string(forKey: issueFloorDefaultsKey)
        )
    }

    static func iso8601String(from date: Date?) -> String {
        guard let date else { return "" }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

private let logger = Logger(subsystem: "eu.vaultsync.app", category: "syncthing")

/// Manages the embedded Syncthing instance lifecycle and state.
@Observable @MainActor
final class SyncthingManager {
    private(set) var isRunning = false
    /// True while `start()` is awaiting the (off-main) bridge start. The UI
    /// keeps showing the calm "Starting…" state during this window.
    private(set) var isStarting = false
    private(set) var deviceID = ""
    private(set) var devices: [DeviceInfo] = []

    /// First-observed-disconnect timestamp per device ID, for every configured
    /// device (the required-device filter is applied by the computed
    /// properties). Mutated by `applyDeviceList(_:)`.
    private var disconnectedSince: [String: Date] = [:]

    /// When the engine last (re)started. Disconnects observed shortly after
    /// this get the longer startup grace period. Cleared on stop.
    private(set) var engineStartedAt: Date?

    /// Length of the reconnecting grace period for a disconnect observed
    /// mid-session. After this many seconds a disconnected required device
    /// migrates from `reconnectingRequiredDeviceIDs` to
    /// `disconnectedRequiredDeviceIDs` and surfaces as a real warning.
    static let reconnectGracePeriod: TimeInterval = 30

    /// Grace period for disconnects observed right after an engine start.
    /// Cold-start reconnects legitimately take longer (empty discovery cache,
    /// possible relay fallback), so the calm "Connecting…" treatment holds
    /// longer before anything looks like a warning.
    static let startupGracePeriod: TimeInterval = 60

    /// How long after engine start a first-observed disconnect still counts
    /// as a cold-start reconnect (and gets `startupGracePeriod`).
    static let startupWindow: TimeInterval = 30

    /// Clock source for the grace-period calculation. Production code uses
    /// the default `{ Date() }`; tests inject a controllable clock via
    /// direct assignment. Intentionally exposed in release builds — this is
    /// a standard clock-injection seam and the production default is a
    /// no-op wrapper over `Date.init()`.
    var now: () -> Date = { Date() }

    private(set) var folders: [FolderInfo] = []
    private(set) var folderStatuses: [String: FolderStatusInfo] = [:]
    /// Folders the path reconcile left where they are although a directory
    /// of their name exists under the selected folder: the bridge refused it
    /// as a copy (#315). Their card says so instead of "storage no longer
    /// exists". Replaced by the reconcile that began last, emptied when the
    /// engine stops.
    private(set) var foldersWithoutTheirStorage: Set<String> = []
    /// Folders the path reconcile left where they are although their own
    /// directory was found under the selected folder: another folder syncs
    /// it, a folder inside it or one around it, and two folders never
    /// overlap (#330, decision 082). Kept like `foldersWithoutTheirStorage`.
    private(set) var foldersOverlappingAnotherFolder: Set<String> = []
    private(set) var conflictFiles: [String: [ConflictInfo]] = [:]
    private(set) var pendingFolders: [PendingFolderInfo] = []
    /// Shares whose accept the engine had not confirmed when the bridge's
    /// wait ended, with the path and selected folder each accept asked for
    /// (#341). Such an accept is still queued in the engine; the poll settles
    /// it once the engine has taken it. Kept in memory only: a new engine has
    /// an empty queue.
    private(set) var acceptsAwaitingConfirmation: [String: WaitingAccept] = [:]
    /// Counts the accepts that were left waiting, never reset: a share whose
    /// waiting accept was settled and that was accepted again gets an entry
    /// that differs from the earlier one, also at the same path.
    private var waitingAcceptsQueued = 0
    private(set) var ignoredPendingFolderIDs: Set<String> = []
    /// Folder IDs the user removed on this iPhone. While a peer still shares
    /// such a folder, its offer is pending again the moment the removal
    /// lands (#341, decision 088), and at the next connection to a peer
    /// that was not connected then — and auto-accepting it would silently
    /// undo the removal. Re-adding is an explicit user
    /// decision (doctrine 002 / #52). Deliberately never pruned: the set
    /// stays tiny and an entry is only lifted by an explicit accept.
    private(set) var userRemovedFolderIDs: Set<String> = []
    /// Settledness of the folder paths that accept decisions judge against
    /// (#56, decision 008). Observable so the UI can hold accept passes while
    /// a path reconcile is in flight and re-fire them once it completes.
    private(set) var pathSettlement = PathSettlement()
    /// What syncs where Obsidian cannot show it (#270, decision 060). Read
    /// on settled paths only — when a reconcile completes and when the
    /// folder list changes after that — and part of `unresolvedIssues`, so
    /// the header and the widget follow (decision 012).
    private(set) var obsidianVisibilityFindings: [ObsidianVisibility.Finding] = []
    /// What the findings were last read from: the folder list and which
    /// folders had finished syncing. The poll replaces `folders` every few
    /// seconds; the findings are read again when either changes.
    private var obsidianVisibilityInputs: [String] = []
    private(set) var hasSeenPendingFolderOffer = false
    /// The last read of the offered shares failed while the engine ran and
    /// this manager polls it (#464, decision 039): the list and the shares
    /// set aside stay as they were, nothing is accepted from the rows last
    /// read, and every place that shows the list says it could not be read
    /// and that the poll reads it again. Cleared by the next list, and by a
    /// stop or a reset — an engine known not to run has its own card.
    private(set) var pendingFoldersUnreadable = false
    private(set) var lastSyncTime: Date?
    private(set) var lastSyncTimeByFolder: [String: Date] = [:]
    private(set) var syncActivity: [SyncEventItem] = []
    private(set) var lastBackgroundSyncOutcome: BackgroundSyncService.SyncOutcome?
    /// The background outcome a fresh folder read has shown to be over (#210,
    /// decision 064): a no-vaults run, followed by a read of one running
    /// engine that lists vaults. Kept in memory only — the persisted outcome,
    /// its activity entry and the diagnostics keep what the run found, and a
    /// new process shows the warning until its own first fresh read.
    private var retiredBackgroundOutcome: BackgroundSyncService.SyncOutcome?
    /// When this process first held `lastBackgroundSyncOutcome`, on the
    /// monotonic clock. The outcome was recorded before that moment, so a
    /// read that starts after it is newer than the run — without comparing
    /// wall-clock times, which a clock set back would hold apart (#210).
    private var backgroundOutcomeSeenAt: TimeInterval = 0

    /// The monotonic clock the #210 ordering runs on.
    nonisolated static func monotonicNow() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }
    private(set) var error: String?
    private(set) var userError: SyncUserError?

    /// Whether any folder is currently syncing or scanning.
    var isAnySyncing: Bool {
        folderStatuses.values.contains { $0.state == "syncing" || $0.state == "scanning" }
    }

    private var pollTask: Task<Void, Never>?
    /// Raised by every stop and every reset of this manager's engine: a
    /// poll's read of the offered shares that began before one is not
    /// applied after it (#464). The manager's own count, so the poll's apply
    /// on the main actor compares without asking the bridge.
    private var engineAttachment = 0
    /// Raised by every `refreshPendingFolders` that read the list: a poll's
    /// read of the offered shares that began before one is older than what
    /// the refresh read, and is not applied after it (#341) — a removal's
    /// refresh lists the share that is back at once, and a poll that read
    /// the list before the removal would take it away again until its next
    /// read. A refresh that read no list leaves the poll's read standing.
    private var pendingFolderRefreshes = 0
    /// Raised by every removal the engine answered as done: a poll's folder
    /// list read before one still shows the removed vault, and is not
    /// applied after it (#341). Shown again until the next poll, the vault
    /// keeps its folder's name taken, and a tap on its share, which is back
    /// at once, would place the share beside it under another name.
    private var folderRemovals = 0
    private var rescanTask: Task<Void, Never>?
    /// Runs once an accept is confirmed, wherever: the app reads the vaults
    /// in the selected folder again (`VaultManager.scanForVaults`). Set where
    /// the app builds both managers.
    @ObservationIgnored var onAcceptConfirmed: (@MainActor () -> Void)?
    /// True once this externally initiated engine generation has used its one
    /// automatic restart after a detected engine death (#61). Reset by every
    /// external lifecycle transition (`stop`, `resetForRestart`,
    /// `adoptRunningEngine`) — deliberately NOT by the auto-restart's own
    /// `start()`, or a crash-looping engine would restart forever.
    private var engineDeathAutoRestartConsumed = false
    /// The Obsidian root the last `reconcileFolderPaths` call used. The
    /// death-detection auto-restart reconciles against it — the root cannot
    /// change mid-session (only a scene-level reconnect updates it, which
    /// triggers its own reconcile).
    private var lastReconcileObsidianRoot: String?
    private var previousFolderStates: [String: String] = [:]
    private var lastBridgeEventID = 0
    private var activityDeduplicationCache: [String: Date] = [:]
    private var nextSyntheticEventID = -1
    private var lastBackgroundOutcomeEventDate: Date?
    private var backgroundSyncObserver: NSObjectProtocol?
    private let syncHistoryStore: SyncHistoryStore
    private static let ignoredPendingFoldersDefaultsKey = "syncthing.ignoredPendingFolderIDs"
    private static let userRemovedFoldersDefaultsKey = "syncthing.userRemovedFolderIDs"
    private static let hasSeenPendingOfferDefaultsKey = "syncthing.hasSeenPendingFolderOffer"
    private static let staleSyncThreshold: TimeInterval = 12 * 60 * 60
    private static let maxSyncActivityItems = 120
    private static let maxFileEventsPerFolderPerPoll = 6

    /// Migration-safe silent auto-apply patterns. Hard-coded to the historical
    /// set so future changes to `IgnorePreset.recommended` (which can grow or
    /// shrink over time) do not silently mutate `.stignore` on existing vaults
    /// during startup auto-merge. The first-run recommendation sheet uses
    /// `IgnorePreset.recommended` separately for UI defaults — see
    /// `SyncFilterRecommendationSheet`.
    private nonisolated static let defaultIgnorePatterns: [String] = [
        ".Trash",
        ".obsidian/workspace.json",
        ".obsidian/workspace-mobile.json",
    ]

    /// Retired preference key from the former automatic last-writer-wins
    /// resolver. Keep the key stable and leave existing values untouched so an
    /// upgrade never rewrites user preferences as part of this safety change.
    nonisolated static let autoResolveStateConflictsKey = "auto-resolve-state-conflicts-v1"

    /// Safety tombstone for the retired automatic resolver (#145). The injected
    /// defaults are deliberately ignored: a missing value, `false`, and a
    /// persisted legacy `true` all leave automatic mutation disabled without
    /// deleting or resetting the stored value.
    nonisolated static func isAutoResolveStateConflictsEnabled(
        defaults _: UserDefaults = .standard
    ) -> Bool {
        false
    }

    private var hasAppliedStartupIgnores = false
    private var activeWidgetSyncStart: Date?
    private var activeWidgetSyncFilesSynced = 0
    private var lastWidgetSyncCompletionTime: Date?
    private var lastWidgetSyncDuration: TimeInterval = 0
    private var lastWidgetSyncFilesSynced = 0
    private var lastWrittenWidgetSnapshot: WidgetSnapshotStore.Snapshot?
    private var lastWrittenIssueFloor: WidgetSnapshotStore.IssueFloor?

    init(syncHistoryStore: SyncHistoryStore = SyncHistoryStore()) {
        self.syncHistoryStore = syncHistoryStore

        ignoredPendingFolderIDs = Self.loadIgnoredPendingFolderIDs()
        userRemovedFolderIDs = Self.loadUserRemovedFolderIDs()
        hasSeenPendingFolderOffer = UserDefaults.standard.bool(forKey: Self.hasSeenPendingOfferDefaultsKey)

        let history = syncHistoryStore.load()
        lastSyncTime = history.globalLastSync
        lastSyncTimeByFolder = history.lastSyncByFolder
        lastWidgetSyncCompletionTime = history.globalLastSync

        lastBackgroundSyncOutcome = BackgroundSyncService.lastSyncOutcome()
        backgroundOutcomeSeenAt = Self.monotonicNow()
        lastBackgroundOutcomeEventDate = lastBackgroundSyncOutcome?.timestamp
        if let outcome = lastBackgroundSyncOutcome {
            appendBackgroundSyncActivityIfNeeded(outcome, force: true)
        }

        backgroundSyncObserver = NotificationCenter.default.addObserver(
            forName: BackgroundSyncService.lastSyncOutcomeDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshBackgroundSyncOutcome()
            }
        }
    }

    struct DeviceInfo: Codable, Identifiable, Sendable {
        let deviceID: String
        let name: String
        let connected: Bool
        let paused: Bool

        var id: String { deviceID }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            deviceID = try container.decode(String.self, forKey: .deviceID)
            name = try container.decode(String.self, forKey: .name)
            connected = try container.decode(Bool.self, forKey: .connected)
            paused = try container.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        }
    }

    struct FolderInfo: Codable, Identifiable, Sendable {
        let id: String
        let label: String
        let path: String
        let type: String
        let paused: Bool
        let deviceIDs: [String]
    }

    struct FolderStatusInfo: Codable, Sendable {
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

        init(payload: SyncBridgeService.FolderStatusPayload) {
            state = payload.state
            stateChanged = payload.stateChanged
            completionPct = payload.completionPct
            globalBytes = payload.globalBytes
            globalFiles = payload.globalFiles
            localBytes = payload.localBytes
            localFiles = payload.localFiles
            needBytes = payload.needBytes
            needFiles = payload.needFiles
            inProgressBytes = payload.inProgressBytes
            errorReason = payload.errorReason
            errorMessage = payload.errorMessage
            errorPath = payload.errorPath
            errorChanged = payload.errorChanged
        }
    }

    struct ConflictInfo: Codable, Identifiable, Sendable {
        let originalPath: String
        let conflictPath: String
        let conflictDate: String
        let deviceShortID: String
        /// The bridge reports that `deviceShortID` is one of this iPhone's
        /// names: its short ID or the folder's index ID (decision 087).
        let thisDevice: Bool

        var id: String { conflictPath }

        init(originalPath: String, conflictPath: String, conflictDate: String, deviceShortID: String, thisDevice: Bool = false) {
            self.originalPath = originalPath
            self.conflictPath = conflictPath
            self.conflictDate = conflictDate
            self.deviceShortID = deviceShortID
            self.thisDevice = thisDevice
        }

        /// A list without `thisDevice` still decodes; none of its copies is shown as this iPhone's.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            originalPath = try container.decode(String.self, forKey: .originalPath)
            conflictPath = try container.decode(String.self, forKey: .conflictPath)
            conflictDate = try container.decode(String.self, forKey: .conflictDate)
            deviceShortID = try container.decode(String.self, forKey: .deviceShortID)
            thisDevice = try container.decodeIfPresent(Bool.self, forKey: .thisDevice) ?? false
        }
    }

    struct PendingFolderInfo: Codable, Identifiable, Hashable, Sendable {
        let id: String
        let label: String
        let offeredBy: [PendingDeviceInfo]
    }

    struct PendingDeviceInfo: Codable, Hashable, Sendable {
        let deviceID: String
        let name: String
        let time: String
    }

    enum SyncIssueSeverity: Sendable {
        case warning
        case critical
    }

    struct SyncIssueItem: Identifiable, Hashable, Sendable {
        enum Kind: String, Sendable {
            case pathCollision
            case nestedFolders
            case folderErrors
            /// A vault syncs into the selected folder itself, where Obsidian
            /// lists vaults instead of showing one (#270).
            case vaultInSelectedFolderItself
            /// The selected folder is not Obsidian's own: Obsidian lists no
            /// vault from it (#270).
            case selectedFolderNotObsidiansOwn
            case disconnectedPeers
            case pendingShares
            case conflicts
            case staleSync
            case backgroundSync
        }

        let kind: Kind
        let title: String
        let message: String
        let remediation: String
        let severity: SyncIssueSeverity
        let count: Int
        let folderID: String?
        let deviceID: String?

        var id: String {
            "\(kind.rawValue)|\(count)|\(folderID ?? "")|\(deviceID ?? "")"
        }
    }

    private struct BridgeEventInfo: Decodable {
        let id: Int
        let type: String
        let time: String
        let relevant: Bool?
        let data: [String: String]?
    }

    var actionablePendingFolders: [PendingFolderInfo] {
        pendingFolders.filter { !ignoredPendingFolderIDs.contains($0.id) }
    }

    /// Pending shares the automatic accept loop may act on: actionable (not
    /// ignored) and not previously removed by the user. A share whose folder
    /// the user removed stays visible as a pending row but is only ever
    /// accepted by an explicit tap (doctrine 002 / #52) — auto-accepting it
    /// would undo the removal moments later while a peer still shares it.
    var autoAcceptEligiblePendingFolders: [PendingFolderInfo] {
        Self.autoAcceptEligible(actionable: actionablePendingFolders, userRemoved: userRemovedFolderIDs)
    }

    /// Pure core of the auto-accept eligibility rule (unit-testable).
    nonisolated static func autoAcceptEligible(
        actionable: [PendingFolderInfo],
        userRemoved: Set<String>
    ) -> [PendingFolderInfo] {
        actionable.filter { !userRemoved.contains($0.id) }
    }

    /// A share waits for a decision — one set aside too — or whether one
    /// does is not known, because the offers could not be read (#464): the
    /// rating prompt waits either way (decision 067).
    var pendingSharesNeedAttention: Bool {
        !pendingFolders.isEmpty || pendingFoldersUnreadable
    }

    var ignoredPendingFolders: [PendingFolderInfo] {
        pendingFolders.filter { ignoredPendingFolderIDs.contains($0.id) }
    }

    /// The order every list of shares, vaults and devices is shown in (#342,
    /// #345): by the name a row shows, compared the way Finder sorts names in
    /// the user's language, then by the row's ID, which is unique, so no two
    /// rows tie. A row without a name (`name` returns nil) comes after every
    /// row with one, by its ID: its row shows no name it could sort by.
    /// Every poll then puts the same rows in the same places: in the order
    /// the engine handed them out, rows swapped places between two polls,
    /// under a tap meant for another row. The bridge answers sorted by ID;
    /// only here is the user's language known. The comparison is the one
    /// `localizedStandardCompare` makes, with the locale passed in so that
    /// tests can pin it: where a letter with an accent goes depends on the
    /// language (Swedish puts Ä after Z).
    nonisolated static func inDisplayOrder<Row>(
        _ rows: [Row],
        name: (Row) -> String?,
        id: (Row) -> String,
        locale: Locale = .current
    ) -> [Row] {
        rows.sorted { lhs, rhs in
            switch (name(lhs), name(rhs)) {
            case (nil, nil):
                return id(lhs) < id(rhs)
            case (nil, _?):
                return false
            case (_?, nil):
                return true
            case let (lhsName?, rhsName?):
                switch lhsName.compare(
                    rhsName,
                    options: [.caseInsensitive, .numeric, .widthInsensitive, .forcedOrdering],
                    locale: locale
                ) {
                case .orderedAscending: return true
                case .orderedDescending: return false
                case .orderedSame: return id(lhs) < id(rhs)
                }
            }
        }
    }

    /// Pending shares in the order the lists show them (#342): by the label,
    /// or the folder ID without one, which is what the row shows
    /// (`PendingSharesView`). In the order they came, each new order also
    /// counted as a change of `pendingFolders` and ran the automatic accept
    /// pass again.
    nonisolated static func pendingFoldersInDisplayOrder(
        _ folders: [PendingFolderInfo],
        locale: Locale = .current
    ) -> [PendingFolderInfo] {
        inDisplayOrder(folders, name: { $0.label.isEmpty ? $0.id : $0.label }, id: \.id, locale: locale)
    }

    /// A name as the lists sort by it (#345): nil when it shows nothing —
    /// empty, only spaces, or only characters that draw nothing, such as a
    /// zero-width space. Sorted as it is, such a name would come before every
    /// letter, a blank row at the top. A device with it goes with the
    /// unnamed ones, a vault by its folder ID.
    nonisolated static func sortableName(_ name: String) -> String? {
        let showsSomething = name.unicodeScalars.contains { scalar in
            let properties = scalar.properties
            if properties.isWhitespace || properties.isDefaultIgnorableCodePoint { return false }
            switch properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .spaceSeparator:
                return false
            default:
                return true
            }
        }
        return showsSomething ? name : nil
    }

    /// The vaults in the order the lists show them (#345): by the label, or
    /// the folder ID without one, which is what a row without a label shows.
    /// Everything that reads `folders` gets this order — the vault rows, the
    /// cards of vaults that cannot be reached, the pickers.
    nonisolated static func foldersInDisplayOrder(
        _ folders: [FolderInfo],
        locale: Locale = .current
    ) -> [FolderInfo] {
        inDisplayOrder(folders, name: { sortableName($0.label) ?? $0.id }, id: \.id, locale: locale)
    }

    /// The devices in the order the lists show them (#345): by name, then by
    /// device ID; a device without a name after every named one, by device
    /// ID — the Devices tab shows it as "Unnamed", and its ID among the names
    /// would put it in a place nobody can tell from the row.
    nonisolated static func devicesInDisplayOrder(
        _ devices: [DeviceInfo],
        locale: Locale = .current
    ) -> [DeviceInfo] {
        inDisplayOrder(devices, name: { sortableName($0.name) }, id: \.deviceID, locale: locale)
    }

    var staleSyncWarning: String? {
        guard !folders.isEmpty else { return nil }
        guard !isAnySyncing else { return nil }
        guard let lastSyncTime else {
            return L10n.tr("No successful sync has been recorded for your vaults yet.")
        }

        let age = Date().timeIntervalSince(lastSyncTime)
        guard age > Self.staleSyncThreshold else { return nil }
        let staleHours = Int(age / 3600)
        if staleHours >= 24 {
            let staleDays = max(1, staleHours / 24)
            return L10n.fmt(
                "Last successful sync was more than %d %@ ago.",
                staleDays,
                staleDays == 1 ? L10n.tr("day") : L10n.tr("days")
            )
        }
        let hours = max(1, staleHours)
        return L10n.fmt(
            "Last successful sync was about %d %@ ago.",
            hours,
            hours == 1 ? L10n.tr("hour") : L10n.tr("hours")
        )
    }

    var folderIDsWithErrors: [String] {
        folderStatuses
            .filter { $0.value.state == "error" }
            .map(\.key)
            .sorted()
    }

    /// When a device's reconnect grace window ends. Disconnects first observed
    /// within `startupWindow` of an engine start get the longer
    /// `startupGracePeriod` (measured from engine start); everything else gets
    /// `reconnectGracePeriod` from the disconnect itself.
    private func graceDeadline(firstDisconnected: Date) -> Date {
        if let engineStartedAt,
           firstDisconnected.timeIntervalSince(engineStartedAt) >= 0,
           firstDisconnected.timeIntervalSince(engineStartedAt) < Self.startupWindow {
            return engineStartedAt.addingTimeInterval(Self.startupGracePeriod)
        }
        return firstDisconnected.addingTimeInterval(Self.reconnectGracePeriod)
    }

    /// True while a disconnected device is still inside its reconnect grace
    /// window — the UI shows a calm "Connecting…" instead of a warning state.
    func isWithinReconnectGrace(deviceID: String) -> Bool {
        guard let since = disconnectedSince[deviceID] else { return false }
        return graceDeadline(firstDisconnected: since) > now()
    }

    /// Required devices whose disconnect is still within its grace period.
    /// Surfaced as a calm "Connecting…" dashboard state, not a warning.
    /// Paused devices are excluded — pausing is intentional, not a reconnect.
    var reconnectingRequiredDeviceIDs: [String] {
        let nowDate = now()
        let required = Set(folders.flatMap(\.deviceIDs))
        let paused = Set(devices.filter(\.paused).map(\.deviceID))
        return disconnectedSince
            .filter {
                graceDeadline(firstDisconnected: $0.value) > nowDate
                    && required.contains($0.key)
                    && !paused.contains($0.key)
            }
            .map(\.key)
            .sorted()
    }

    /// Required devices that have been disconnected for longer than their grace
    /// period, plus any required device that has never appeared in the device
    /// list at all (e.g. peer removed from config but still listed on a folder).
    /// Paused devices are excluded — an intentionally paused peer must not
    /// raise the "required device disconnected" issue.
    var disconnectedRequiredDeviceIDs: [String] {
        let nowDate = now()
        let required = Set(folders.flatMap(\.deviceIDs))
        let paused = Set(devices.filter(\.paused).map(\.deviceID))
        let stale = disconnectedSince
            .filter {
                graceDeadline(firstDisconnected: $0.value) <= nowDate
                    && required.contains($0.key)
                    && !paused.contains($0.key)
            }
            .map(\.key)

        let unresolvedUnknown = required.subtracting(Set(devices.map(\.deviceID)))

        return Array(Set(stale).union(unresolvedUnknown)).sorted()
    }

    /// Number of distinct files that currently have at least one conflict
    /// copy. Counts files, not copies: with `MaxConflicts: 10` a single
    /// churn-prone file can accumulate many copies, and counting each copy
    /// made the home-screen banner shout "10 conflicts" for what is one
    /// decision.
    var unresolvedConflictCount: Int {
        conflictFiles.values.reduce(0) { $0 + Set($1.map(\.originalPath)).count }
    }

    var unresolvedIssues: [SyncIssueItem] {
        var issues: [SyncIssueItem] = []

        // Two or more folders sharing one local path is active data corruption
        // (issue #45): Syncthing merges their contents and pushes the mix to
        // every peer. The launch-time guard pauses them to stop the bleeding;
        // this is the most severe issue, so it leads the list and stays up until
        // the user separates the vaults. Same canonical-path rule as the
        // accept-time guard so detection can never disagree with it.
        let collisionGroups = PathCollisionGuard.collidingFolderGroups(
            folders.map { (id: $0.id, path: $0.path) },
            canonicalize: FolderPathReconciler.canonical
        )
        if !collisionGroups.isEmpty {
            let affectedCount = collisionGroups.reduce(0) { $0 + $1.count }
            issues.append(
                SyncIssueItem(
                    kind: .pathCollision,
                    title: L10n.tr("Two Vaults Are Sharing One Folder"),
                    message: L10n.tr("Two or more vaults sync into the same local folder, so their contents are being mixed together. The affected vaults have been paused to stop further damage."),
                    remediation: L10n.tr("Read all the steps first: this message is shown only while vaults share a folder.\n1. If the files are already mixed, first copy to a folder outside your vaults every note written or changed since the clean copy on your computer was made. Do this on this iPhone too, in the Files app. Then restore the clean copy on your computer.\n2. Remove an affected vault on this iPhone, then accept the vault again under Pending Shares once it shows there — it moves into its own folder.\n3. If you made that folder in step 1, wait until the vault's notes have arrived in its new folder. Then copy the notes you set aside back into the vaults they belong to, keeping both versions of every note whose text differs."),
                    severity: .critical,
                    count: affectedCount,
                    folderID: collisionGroups.flatMap { $0 }.min(),
                    deviceID: nil
                )
            )
        }

        // A folder nested inside another folder's directory is the same
        // corruption one level down: the outer vault syncs the inner vault's
        // files as its own content, and a peer deleting that stray copy would
        // wipe the inner vault everywhere (#45 follow-up). Paused by the same
        // launch-time guard; surfaced as its own issue because the recovery
        // differs — re-select the container folder, then remove the inner vault.
        let nestedIDs = PathCollisionGuard.nestedFolderIDs(
            folders.map { (id: $0.id, path: $0.path) },
            canonicalize: FolderPathReconciler.canonical
        )
        if !nestedIDs.isEmpty {
            issues.append(
                SyncIssueItem(
                    kind: .nestedFolders,
                    title: L10n.tr("One Vault Is Nested Inside Another"),
                    message: L10n.tr("A vault's folder is inside another vault's folder, so the outer vault syncs the inner vault's notes to its own devices. The affected vaults have been paused to stop further mixing."),
                    remediation: L10n.tr("Read all the steps first: this message is shown only while one vault's folder is inside another's.\n1. Select the folder that contains your vaults (\"On My iPhone\" → \"Obsidian\") as VaultSync's Obsidian directory.\n2. Remove the inner vault on this iPhone and accept the inner vault again under Pending Shares once it shows there — it gets its own folder.\n3. Keep the leftover copy inside the outer vault until the inner vault's notes have arrived in its new folder.\n4. Then copy from the leftover copy into the inner vault every note the inner vault does not have and every note whose text differs, keeping both versions. Do this on this iPhone in the Files app, and on each device where you will delete the leftover copy.\n5. Only afterwards, delete the leftover copy inside the outer vault on your other devices."),
                    severity: .critical,
                    count: nestedIDs.count,
                    folderID: nestedIDs.min(),
                    deviceID: nil
                )
            )
        }

        // Folders stuck on a stale/inaccessible path are surfaced by their own
        // guided "remove / reconnect" card, so exclude them here to avoid
        // double-listing them with the generic (and, for them, useless)
        // "rescan failed vaults" remediation.
        let erroredFolderIDs = folderIDsOnTheErrorsCard
        if !erroredFolderIDs.isEmpty {
            let count = erroredFolderIDs.count
            issues.append(
                SyncIssueItem(
                    kind: .folderErrors,
                    title: count == 1 ? L10n.tr("1 Vault Has Sync Errors") : L10n.fmt("%d Vaults Have Sync Errors", count),
                    message: L10n.tr("At least one folder is currently in an error state."),
                    // A rescan cannot recreate a missing folder marker — when
                    // marker loss is the only error, pointing at it would
                    // misdirect the recovery (#65).
                    remediation: hasRescanableFolderErrors
                        ? L10n.tr("Rescan failed vaults, then verify folder access and permissions.")
                        : L10n.tr("Follow the recovery steps shown with the affected vault — rescanning cannot fix a vault folder that was moved or deleted."),
                    severity: .critical,
                    count: count,
                    folderID: erroredFolderIDs.first,
                    deviceID: nil
                )
            )
        }

        issues.append(contentsOf: Self.obsidianVisibilityIssues(
            findings: obsidianVisibilityFindings,
            labels: Dictionary(
                folders.map { ($0.id, $0.label.isEmpty ? $0.id : $0.label) },
                uniquingKeysWith: { first, _ in first }
            ),
            // Its text follows the rule its folder picker follows (#310);
            // asked only when there is such a notice, since it looks at disk.
            selectedFolderVaults: obsidianVisibilityFindings.contains { $0.kind == .selectedFolderNotAnAppFolder }
                ? selectedFolderVaults
                : nil
        ))

        if !disconnectedRequiredDeviceIDs.isEmpty {
            let count = disconnectedRequiredDeviceIDs.count
            issues.append(
                SyncIssueItem(
                    kind: .disconnectedPeers,
                    title: count == 1 ? L10n.tr("1 Required Device Is Disconnected") : L10n.fmt("%d Required Devices Are Disconnected", count),
                    message: L10n.tr("Some shared peers are offline or unreachable right now."),
                    remediation: L10n.tr("Reconnect devices or add missing peers to restore continuous sync."),
                    severity: .warning,
                    count: count,
                    folderID: nil,
                    deviceID: disconnectedRequiredDeviceIDs.first
                )
            )
        }

        let pendingCount = actionablePendingFolders.count
        if pendingCount > 0 {
            issues.append(
                SyncIssueItem(
                    kind: .pendingShares,
                    title: pendingCount == 1 ? L10n.tr("1 Pending Share Needs Attention") : L10n.fmt("%d Pending Shares Need Attention", pendingCount),
                    message: L10n.tr("Pending shares are waiting to be accepted before sync can start."),
                    remediation: L10n.tr("Accept a share to activate syncing for that vault."),
                    severity: .warning,
                    count: pendingCount,
                    folderID: actionablePendingFolders.first?.id,
                    deviceID: actionablePendingFolders.first?.offeredBy.first?.deviceID
                )
            )
        }

        if unresolvedConflictCount > 0 {
            let firstFolderID = conflictFiles
                .filter { !$0.value.isEmpty }
                .sorted(by: { $0.key < $1.key })
                .first?
                .key
            issues.append(
                SyncIssueItem(
                    kind: .conflicts,
                    title: unresolvedConflictCount == 1 ? L10n.tr("1 Conflict Needs Resolution") : L10n.fmt("%d Conflicts Need Resolution", unresolvedConflictCount),
                    message: L10n.tr("Conflicts mean multiple versions exist and need a manual decision."),
                    remediation: L10n.tr("Open conflicts and choose which version to keep."),
                    severity: .warning,
                    count: unresolvedConflictCount,
                    folderID: firstFolderID,
                    deviceID: nil
                )
            )
        }

        if let staleSyncWarning {
            issues.append(
                SyncIssueItem(
                    kind: .staleSync,
                    title: L10n.tr("Sync Activity Looks Stale"),
                    message: staleSyncWarning,
                    remediation: L10n.tr("Trigger a vault rescan to refresh sync state."),
                    severity: .warning,
                    count: 1,
                    folderID: nil,
                    deviceID: nil
                )
            )
        }

        if let backgroundIssue = backgroundSyncIssueItem() {
            issues.append(backgroundIssue)
        }

        return issues
    }

    /// The notices for vaults Obsidian cannot show (#270). Warnings, not
    /// critical: the sync is intact and nothing is being damaged — the vault
    /// is only in a place Obsidian does not list. The remediation is the
    /// whole way out, because nothing is moved for the user (decisions 002,
    /// 003). It never names "up to date" as the moment to remove a vault:
    /// that status says this iPhone needs nothing from its peers, not that a
    /// peer has what was changed here. And it never asks for the earlier
    /// copy to be deleted — that copy may hold the only version of a note.
    /// Pure, so the copy and the tier are unit-testable.
    ///
    /// `selectedFolderVaults` is the rule's answer for the selected folder
    /// (#310); without it, the finding's own vaults stand for it.
    nonisolated static func obsidianVisibilityIssues(
        findings: [ObsidianVisibility.Finding],
        labels: [String: String],
        selectedFolderVaults: SelectedFolderVaults? = nil
    ) -> [SyncIssueItem] {
        findings.map { finding in
            let names = finding.folderIDs.map { labels[$0] ?? $0 }
            switch finding.kind {
            case .vaultInSelectedFolderItself:
                return SyncIssueItem(
                    kind: .vaultInSelectedFolderItself,
                    title: L10n.tr("Obsidian Cannot Show This Vault"),
                    message: L10n.fmt(
                        "“%@” syncs straight into the folder you selected instead of into a folder of its own. Obsidian shows only the folders inside its folder as vaults, so the notes arrive, but the vault never appears in Obsidian.",
                        names.joined(separator: ", ")
                    ),
                    remediation: L10n.tr("Syncing continues, and VaultSync moves nothing on its own. To see the vault in Obsidian:\n1. Make sure another device has everything you changed on this iPhone, then remove the vault here.\n2. The vault is offered again as soon as the device that shares it is connected.\n3. Accept the vault again under Pending Shares — it gets a folder of its own.\nThe copy that already arrived stays where it is."),
                    severity: .warning,
                    count: finding.folderIDs.count,
                    folderID: finding.folderIDs.first,
                    deviceID: nil
                )
            case .selectedFolderNotAnAppFolder:
                // What the notice says follows the rule its folder picker
                // follows (#310, decision 060): while another folder may be
                // selected — no vault there whose directory is there — it
                // names that step; while vaults are set up there, removing
                // them first; while that cannot be told, that it waits.
                let answer = selectedFolderVaults ?? .known(finding.folderIDs)
                let remediation: String
                if answer.allowAnotherFolder {
                    remediation = Self.selectObsidiansFolderStep
                } else if answer == .unknown {
                    remediation = L10n.tr("VaultSync cannot tell yet which vaults are set up in this folder. Once it can, this notice says what to do.")
                } else {
                    remediation = Self.removeTheVaultsFirstSteps
                }
                return SyncIssueItem(
                    kind: .selectedFolderNotObsidiansOwn,
                    title: L10n.tr("Obsidian Cannot Show Vaults From This Folder"),
                    message: names.isEmpty || answer.allowAnotherFolder
                        ? L10n.tr("The folder VaultSync is connected to is not Obsidian's own folder. Obsidian lists only the folders directly inside its own folder as vaults, so a vault that syncs here never appears there as a vault.")
                        : L10n.fmt(
                            "The folder VaultSync is connected to is not Obsidian's own folder. Obsidian lists only the folders directly inside its own folder as vaults, so what syncs here never appears there as a vault: %@.",
                            names.joined(separator: ", ")
                        ),
                    // Another folder is offered only once nothing is set
                    // up here: selecting one earlier would cut the vaults
                    // off from the folder they live in.
                    remediation: remediation,
                    severity: .warning,
                    count: finding.folderIDs.count,
                    folderID: finding.folderIDs.first,
                    deviceID: nil
                )
            }
        }
    }

    /// The notice's step while another folder may be selected.
    private nonisolated static var selectObsidiansFolderStep: String {
        L10n.tr("Tap Select Obsidian's Folder. In the picker, tap Browse at the bottom, then \"On My iPhone\" → \"Obsidian\", and tap Open there, without opening one of your vaults. If two folders there are named \"Obsidian\", Obsidian's own is the one that holds the vault you created in Obsidian on this iPhone, and it may carry Obsidian's icon; the other was made by hand. If no \"Obsidian\" there holds a vault you created in Obsidian on this iPhone, open Obsidian and create one with \"Store in iCloud\" turned off first. After that, accept the vaults you stopped syncing here under Pending Shares once they show there.")
    }

    /// The notice's steps while vaults are set up in the selected folder.
    private nonisolated static var removeTheVaultsFirstSteps: String {
        L10n.tr("Syncing continues, and VaultSync moves nothing on its own. To see your vaults in Obsidian:\n1. Make sure another device has everything you changed on this iPhone, then remove the vaults here.\n2. This notice then offers Select Obsidian's Folder. Tap it. In the picker, tap Browse at the bottom, then \"On My iPhone\" → \"Obsidian\", and tap Open there, without opening one of your vaults. If two folders there are named \"Obsidian\", Obsidian's own is the one that holds the vault you created in Obsidian on this iPhone, and it may carry Obsidian's icon; the other was made by hand. If no \"Obsidian\" there holds a vault you created in Obsidian on this iPhone, open Obsidian and create one with \"Store in iCloud\" turned off first.\n3. Accept the shares again under Pending Shares once they show there, which they do while the devices that share them are connected.\nThe copies that already arrived stay where they are.")
    }

    /// Whether a notice may open the folder picker: only the one about the
    /// selected folder, and only while no vault is set up in that folder —
    /// the rule every place that offers the picker holds (decision 060). A
    /// new selected folder replaces the one grant the vaults are read
    /// through; the container-move repair would then take each of them for
    /// a folder whose storage is gone and could re-point it (decision 003).
    /// Pure, so the rule is pinned by a test instead of living in a view.
    nonisolated static func noticeOffersFolderPicker(
        _ issue: SyncIssueItem,
        selectedFolderVaults: SelectedFolderVaults
    ) -> Bool {
        issue.kind == .selectedFolderNotObsidiansOwn && selectedFolderVaults.allowAnotherFolder
    }

    /// The vaults set up in the selected folder, as far as can be told
    /// (#310, decision 060). The folder picker is offered, and a folder other
    /// than the selected one is taken, only while there are none: a new
    /// selection replaces the one grant those vaults are read through and
    /// cuts them off from the folder they live in.
    enum SelectedFolderVaults: Equatable, Sendable {
        /// The other vaults whose folder is the selected folder or lies in
        /// it; empty when none.
        case known([String])
        /// Not to be told yet: no engine, paths not settled, or the engine's
        /// folder list not in. Counts as vaults that are set up there.
        case unknown

        var allowAnotherFolder: Bool { self == .known([]) }

        /// The same answer for one vault's own card: that vault is not one
        /// of the others.
        func excluding(_ id: String) -> Self {
            if case .known(let ids) = self { return .known(ids.filter { $0 != id }) }
            return self
        }
    }

    /// What a look at a vault's directory on disk found, at the moment of
    /// asking (#310).
    enum DirectoryLook: Equatable, Sendable {
        /// A directory is at the path.
        case there
        /// The path does not exist, a part of it is not a directory, or a
        /// file is in its place: the vault's directory is not there.
        case notThere
        /// The look failed for another reason — the folder cannot be read,
        /// for one — so it cannot tell.
        case cannotTell
    }

    /// The look the rule takes: `stat` the path. Only a failure that says
    /// the path does not exist, or what is there is no directory, counts as
    /// not there; any other failure cannot tell.
    nonisolated static func lookAtDirectory(_ path: String) -> DirectoryLook {
        var info = stat()
        guard stat(path, &info) == 0 else {
            switch errno {
            case ENOENT, ENOTDIR: return .notThere
            default: return .cannotTell
            }
        }
        return (info.st_mode & S_IFMT) == S_IFDIR ? .there : .notThere
    }

    /// The rule, pure. Nothing is selected, or the selected folder cannot be
    /// read (access lost): no vault syncs through it, so nothing is cut off.
    /// Otherwise the engine has to run, the paths have to be settled (008)
    /// and its folder list to be in — an empty list reads as "nothing syncs
    /// here" — or the answer is `unknown`. Then every folder other than
    /// `excluding` whose path is the selected folder or lies in it counts —
    /// paused, stopped in its place or in any error — unless a look at the
    /// disk, made now, finds its directory not there: then a new selection
    /// takes nothing from it. Not the folder's last polled status: a reason
    /// the bridge takes from the engine's message is not checked on disk,
    /// and the engine keeps an error until its next scan, so a vault whose
    /// directory is there — one that cannot be read, or can be read again —
    /// would drop out. A look that cannot tell counts. Paths compare
    /// canonical and without regard to case, as `ObsidianVisibility` does.
    nonisolated static func vaultsSyncing(
        inSelectedFolder selectedRoot: String?,
        engineRunning: Bool,
        pathsSettled: Bool,
        folderListPending: Bool,
        folders: [(id: String, path: String)],
        excluding: String? = nil,
        lookAtDirectory: (String) -> DirectoryLook = SyncthingManager.lookAtDirectory,
        canonicalize: (String) -> String = FolderPathReconciler.canonical
    ) -> SelectedFolderVaults {
        guard let selectedRoot else { return .known([]) }
        guard engineRunning, pathsSettled, !folderListPending else { return .unknown }
        let rootKey = canonicalize(selectedRoot).lowercased()
        return .known(folders.filter { folder in
            guard folder.id != excluding else { return false }
            let key = canonicalize(folder.path).lowercased()
            guard key == rootKey || key.hasPrefix(rootKey + "/") else { return false }
            return lookAtDirectory(folder.path) != .notThere
        }.map(\.id).sorted())
    }

    /// The rule over this manager's state. `selectedRoot` is the selected
    /// folder as the caller holds it, nil when none is selected or it cannot
    /// be read.
    func vaultsSyncingInSelectedFolder(selectedRoot: String?) -> SelectedFolderVaults {
        Self.vaultsSyncing(
            inSelectedFolder: selectedRoot,
            engineRunning: isRunning,
            pathsSettled: pathSettlement.settled,
            folderListPending: Self.folderListIsPending(
                engineFolderCount: folders.count,
                recordedFolderCount: FolderPathReconciler.loadRel().count
            ),
            folders: folders.map { (id: $0.id, path: $0.path) },
            lookAtDirectory: directoryLook
        )
    }

    /// How the rule looks at a vault's directory; tests put in their own.
    @ObservationIgnored var directoryLook: (String) -> DirectoryLook = SyncthingManager.lookAtDirectory

    /// The selected folder as the last path reconcile was given it — the
    /// one the cards and the notice judge by.
    var selectedFolderVaults: SelectedFolderVaults {
        #if DEBUG
        if let _previewSelectedFolderVaults { return _previewSelectedFolderVaults }
        #endif
        return vaultsSyncingInSelectedFolder(selectedRoot: lastReconcileObsidianRoot)
    }

    /// Whether a notice can be put away: there has to be a vault that is
    /// being kept where it is. For the notice about the selected folder, by
    /// the rule its folder picker follows (#310): while another folder may be
    /// selected, no vault there is kept from it.
    nonisolated static func noticeOffersKeeping(
        _ issue: SyncIssueItem,
        selectedFolderVaults: SelectedFolderVaults = .unknown
    ) -> Bool {
        switch issue.kind {
        case .vaultInSelectedFolderItself:
            return issue.count > 0
        case .selectedFolderNotObsidiansOwn:
            return issue.count > 0 && !selectedFolderVaults.allowAnotherFolder
        default:
            return false
        }
    }

    /// Re-read the findings — on settled paths only, like every decision
    /// that depends on where folders live (decision 008): before the
    /// reconcile has run, a folder may still carry the path of a container
    /// that no longer exists.
    private func refreshObsidianVisibility() {
        guard pathSettlement.settled else { return }
        obsidianVisibilityInputs = currentObsidianVisibilityInputs()
        if Self.folderListIsPending(
            engineFolderCount: folders.count,
            recordedFolderCount: FolderPathReconciler.loadRel().count
        ) {
            if !obsidianVisibilityFindings.isEmpty { obsidianVisibilityFindings = [] }
            return
        }
        let found = ObsidianVisibility.findingsLive(
            selectedRoot: lastReconcileObsidianRoot,
            folders: folders.map { (id: $0.id, path: $0.path) },
            mayRemember: { self.hasFinishedSyncing(folderID: $0) }
        )
        if found != obsidianVisibilityFindings {
            obsidianVisibilityFindings = found
        }
    }

    /// The engine reports no folder although the reconciler's record holds
    /// some: its list has not arrived yet (the reconcile waits a few seconds
    /// for it and then settles regardless). Nothing can be said about what
    /// syncs where — least of all "nothing syncs here", which is what opens
    /// the folder picker. The poll reads the findings once the list is in.
    nonisolated static func folderListIsPending(engineFolderCount: Int, recordedFolderCount: Int) -> Bool {
        engineFolderCount == 0 && recordedFolderCount > 0
    }

    /// Read the findings again when the folder list or a folder's
    /// "finished syncing" changed since they were last read. Called from the
    /// poll: the engine may deliver its folder list only after the reconcile
    /// settled — a finding read from an empty list says "nothing syncs
    /// here" and would offer the folder picker over vaults that do (#270).
    private func refreshObsidianVisibilityIfInputsChanged() {
        guard pathSettlement.settled else { return }
        if currentObsidianVisibilityInputs() != obsidianVisibilityInputs {
            refreshObsidianVisibility()
        }
    }

    private func currentObsidianVisibilityInputs() -> [String] {
        folders.map { "\($0.id)|\($0.path)|\(hasFinishedSyncing(folderID: $0.id))" }
    }

    /// The folder has exchanged everything with a peer at least once and
    /// needs nothing now: what it holds is what the share holds.
    private func hasFinishedSyncing(folderID: String) -> Bool {
        guard let status = folderStatuses[folderID] else { return false }
        return status.state == "idle" && status.needFiles == 0 && lastSyncTimeByFolder[folderID] != nil
    }

    /// The user keeps the setup a notice is about: it stays away for these
    /// vaults, or for this selected folder while vaults sync there. Nothing
    /// else changes.
    func keepSetupDespiteObsidianVisibility(kind: ObsidianVisibility.Kind) {
        let tokens = obsidianVisibilityFindings.filter { $0.kind == kind }.flatMap(\.tokens)
        guard !tokens.isEmpty else { return }
        ObsidianVisibility.record(tokens)
        refreshObsidianVisibility()
    }

    /// The selected folder is one Obsidian lists no vault from, and the user
    /// has not chosen to keep it: no share goes there without a tap (#270).
    var selectedFolderHidesVaultsFromObsidian: Bool {
        obsidianVisibilityFindings.contains { $0.kind == .selectedFolderNotAnAppFolder }
    }

    private func backgroundSyncIssueItem() -> SyncIssueItem? {
        guard let outcome = lastBackgroundSyncOutcome else { return nil }
        guard outcome.result.shouldSurfaceIssue else { return nil }
        // Only the very outcome a fresh read retired: a newer one — of any
        // kind — surfaces again (#210).
        guard outcome != retiredBackgroundOutcome else { return nil }

        let severity: SyncIssueSeverity
        switch outcome.result {
        case .bridgeStartFailed, .noBookmarkAccess, .failed:
            severity = .critical
        case .noFoldersConfigured, .notIdleBeforeDeadline:
            severity = .warning
        case .synced, .alreadyIdle, .settledWithFolderError:
            return nil
        }

        let trigger = localizedTriggerReason(outcome.triggerReason)
        let detail = outcome.detail ?? outcome.result.issueMessage

        return SyncIssueItem(
            kind: .backgroundSync,
            title: outcome.result.issueTitle,
            message: L10n.fmt("%@ (Trigger: %@)", detail, trigger),
            remediation: outcome.result.remediation,
            severity: severity,
            count: 1,
            folderID: nil,
            deviceID: nil
        )
    }

    /// Start Syncthing using the app's Documents directory.
    ///
    /// The bridge call loads certificates, parses the config, and opens the
    /// SQLite index database — blocking work that used to stall the main
    /// thread (and the launch frame) on big vaults, so it runs detached and
    /// the method is `async`. Re-entrant calls during an in-flight start are
    /// no-ops, mirroring the `isRunning` guard.
    func start() async {
        await start(waitingForBackgroundStopUpTo: 35)
    }

    /// `backgroundStopTimeout` bounds the wait for an in-flight background
    /// stop like the bridge's own stop deadline; tests shorten it.
    func start(waitingForBackgroundStopUpTo backgroundStopTimeout: TimeInterval) async {
        guard !isRunning, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }

        let configDir = Self.configDirectory()
        logger.info("Starting Syncthing")

        // Claim first, so no new background stop can begin; then wait for a
        // stop that is already in flight — starting into it would bounce off
        // the bridge's "already running" or attach to the dying engine (#183).
        // The wait is bounded like the bridge's own stop deadline.
        BackgroundSyncService.lifecycleLock.withLock { $0.claimForegroundForStart() }
        let stopCleared = await BackgroundSyncService.waitForBackgroundStopToClear(timeout: backgroundStopTimeout)
        guard stopCleared else {
            // Starting now would run into the bridge's own refusal ("the
            // previous engine is still stopping") and show it as a start
            // failure. Give the lifecycle back so the background handler can
            // finish, and say what is happening; the next scene activation
            // or pull-to-refresh starts again (#183).
            BackgroundSyncService.lifecycleLock.withLock { $0.releaseForeground() }
            logger.warning("A background engine stop did not clear in time — start deferred")
            error = "background engine stop still in progress"
            userError = SyncUserError(
                category: .syncthingNotRunning,
                title: L10n.tr("Sync Engine Still Stopping"),
                message: L10n.tr("A background run is still shutting the engine down."),
                remediation: L10n.tr("Wait a moment, then reopen VaultSync or pull to refresh."),
                technicalDetails: nil
            )
            return
        }

        // The claim taken above is not still held just because the wait
        // succeeded: `scenePhase == .background` releases it while this start
        // waits (`VaultSyncApp` -> `releaseForegroundLifecycleLock`).
        // Starting anyway leaves an engine nobody owns — the next background
        // handler may stop it right away while this manager keeps polling it
        // as running (#183, decision 040).
        switch BackgroundSyncService.reclaimForegroundForStart() {
        case .held, .reclaimed:
            break
        case .abandonedSceneLeftForeground:
            logger.info("The scene left the foreground while the start waited — the engine stays with the background handlers")
            return
        }

        let startError = await Task.detached(priority: .userInitiated) {
            SyncBridgeService.startSyncthing(configDir: configDir)
        }.value

        if let err = startError {
            BackgroundSyncService.lifecycleLock.withLock { $0.releaseForeground() }
            logger.error("Failed to start Syncthing")
            error = err
            userError = SyncUserError.from(rawMessage: err, fallbackTitle: L10n.tr("Could Not Start Sync"))
            return
        }

        engineStartedAt = now()
        isRunning = true
        deviceID = SyncBridgeService.deviceID()
        error = nil
        userError = nil
        logger.info("Syncthing started")

        startPolling()
    }

    /// Attach this manager to an engine that is already running but was
    /// started outside the manager — by a background handler
    /// (`BackgroundSyncService.performBackgroundSync`) in a process iOS
    /// launched in the background, before the foreground scene ever ran
    /// `start()` (#60). Restores manager state and starts polling; the caller
    /// must fire `reconcileFolderPaths` afterwards — until that reconcile
    /// completes, the adopted engine's paths count as unsettled and accept
    /// decisions stay held (decision 008; the fresh `pathSettlement`
    /// generation enforces this without a special case).
    ///
    /// Returns false when there is no running engine to adopt after all (it
    /// stopped between the caller's check and the claim) — the caller should
    /// fall back to a cold `start()`.
    func adoptRunningEngine() -> Bool {
        guard !isRunning, !isStarting else { return isRunning }

        // Claim the lifecycle lock BEFORE verifying the engine still runs —
        // never the other way around. The background handlers claim their
        // stop under this same lock (`stopEngineIfBackgroundOwned`), so
        // claiming first closes the window in which a finishing background
        // sync would stop the engine under the freshly adopted foreground.
        // Verify-then-claim re-opens that window: the engine could pass the
        // check and be stopped before the claim lands, leaving the manager
        // attached to nothing. And a stop already claimed refuses the
        // adoption outright (#183): that engine is about to die, so the
        // caller cold-starts instead — `start()` waits for the stop to clear.
        let claim = BackgroundSyncService.lifecycleLock.withLock { $0.claimForegroundForAdoption() }
        guard claim == .claimed else {
            logger.info("Adoption refused: a background engine stop is in flight — cold-starting instead")
            return false
        }

        guard SyncBridgeService.isRunning() else {
            // Nothing to adopt — release the claim so background handlers
            // regain lifecycle ownership, and let the caller cold-start.
            BackgroundSyncService.lifecycleLock.withLock { $0.releaseForeground() }
            return false
        }

        engineStartedAt = now()
        isRunning = true
        deviceID = SyncBridgeService.deviceID()
        error = nil
        userError = nil
        // Adoption is an external lifecycle transition: the adopted
        // generation gets a fresh death-auto-restart budget (#61).
        engineDeathAutoRestartConsumed = false
        logger.info("Adopted running Syncthing engine started by a background handler")

        startPolling()
        return true
    }

    /// Re-derive and correct every folder's absolute path from the current
    /// Obsidian root before a stale path can strand a folder in a permanent
    /// access error (issue #25). Safe to call on every engine start — unchanged
    /// paths are a no-op. The blocking bridge work runs off the main actor.
    ///
    /// Returns the reconcile task so a caller can sequence work after paths
    /// have settled: an accept pass that runs concurrently would compute its
    /// occupied-path set from the pre-reconcile folder list — stale exactly
    /// when the user is repairing a container move (#53).
    @discardableResult
    func reconcileFolderPaths(obsidianRoot: String?) -> Task<Void, Never> {
        lastReconcileObsidianRoot = obsidianRoot
        guard isRunning else { return Task {} }
        // Mark paths unsettled BEFORE the detached work exists: the poll loop
        // can deliver pendingFolders at any suspension point, and an accept
        // pass must find the hold already in place (#56).
        let token = pathSettlement.reconcileBegan()
        // Run the blocking bridge work off the main actor; only the final
        // folder-list refresh hops back to the main actor.
        return Task.detached(priority: .utility) { [weak self] in
            // Wait briefly for the engine to load its folder list after start.
            for _ in 0..<12 {
                guard SyncBridgeService.isRunning() else {
                    // Engine died mid-wait: nothing was reconciled. Abandon —
                    // never settle — so accept decisions stay held until a
                    // fresh start's reconcile completes (#56).
                    await self?.markReconcile(token: token, completed: false)
                    return
                }
                let json = SyncBridgeService.getFoldersJSON()
                if json != "[]", !json.isEmpty { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            let outcome = FolderPathReconciler.reconcileLive(obsidianRoot: obsidianRoot)
            // With paths settled, pause any folders an older version already
            // merged onto one local path (#45 migration shield) — once each.
            // Runs before the refresh below so the new paused state and the
            // critical banner surface on this same launch.
            PathCollisionGuard.pauseCollisionsLive()
            await self?.refreshFolders()
            await self?.markReconcile(token: token, completed: true, outcome: outcome)
        }
    }

    /// Record a reconcile outcome on the main actor. Completion settles paths
    /// and releases held accept passes; abandonment only releases the
    /// in-flight count and keeps accepts held (see `PathSettlement`).
    private func markReconcile(
        token: PathSettlement.Token,
        completed: Bool,
        outcome: FolderPathReconciler.Outcome = FolderPathReconciler.Outcome()
    ) {
        if completed {
            // Only the pass that began last, in this engine generation, says
            // which folders have a copy in their place — and only for the
            // folders that are still configured (#315).
            if pathSettlement.reconcileFinished(token: token) {
                foldersWithoutTheirStorage = outcome.cut(to: folders.map(\.id)).notTheirStorage
                foldersOverlappingAnotherFolder = outcome.cut(to: folders.map(\.id)).overlapsAnotherFolder
            }
            refreshObsidianVisibility()
        } else {
            pathSettlement.reconcileAbandoned(token: token)
        }
    }

    /// Stop the running Syncthing instance.
    func stop() {
        stopPolling()
        engineAttachment += 1
        if let stopError = SyncBridgeService.stopSyncthing() {
            // The engine finishes stopping in the background and the bridge
            // refuses a new start until it has (#181). Bridge-constant text,
            // no user data.
            logger.warning("Stopping the sync engine overran its deadline: \(stopError, privacy: .public)")
        }
        BackgroundSyncService.lifecycleLock.withLock { $0.releaseForeground() }
        isRunning = false
        deviceID = ""
        devices = []
        disconnectedSince.removeAll()
        engineStartedAt = nil
        folders = []
        folderStatuses = [:]
        conflictFiles = [:]
        pendingFolders = []
        acceptsAwaitingConfirmation = [:]
        pendingFoldersUnreadable = false
        // New generation: accepts hold until the next start's reconcile
        // completes, and a still-running reconcile's late outcome is ignored
        // (#56).
        pathSettlement.reset()
        foldersWithoutTheirStorage = []
        foldersOverlappingAnotherFolder = []
        obsidianVisibilityFindings = []
        obsidianVisibilityInputs = []
        lastBridgeEventID = 0
        activityDeduplicationCache = [:]
        nextSyntheticEventID = -1
        error = nil
        userError = nil
        engineDeathAutoRestartConsumed = false
        logger.info("Syncthing stopped")
    }

    /// Add a peer device by Device ID.
    func addDevice(id: String, name: String) -> String? {
        let result = SyncBridgeService.addDevice(deviceID: id, name: name)
        if result == nil {
            refreshDevices()
        }
        return result
    }

    /// Remove a peer device by Device ID.
    func removeDevice(id: String) -> String? {
        let result = SyncBridgeService.removeDevice(deviceID: id)
        if result == nil {
            refreshDevices()
        }
        return result
    }

    // MARK: - Folder management

    /// Add a new folder.
    func addFolder(id: String, label: String, path: String) -> String? {
        let result = SyncBridgeService.addFolder(id: id, label: label, path: path)
        if result == nil {
            refreshFolders()
            let folderID = id
            Task.detached {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                Self.applyDefaultIgnoresIfNeeded(folderID: folderID)
            }
        }
        return result
    }

    /// Remove a folder by ID.
    func removeFolder(id: String) -> String? {
        // Never auto-re-accept a share the user just removed: while a peer
        // still shares the folder, its offer is back the moment the removal
        // lands, and silently pulling it back in would undo the removal
        // (doctrine 002 / #52). The engine writes that offer itself, inside
        // the commit that removes the folder, from what each connected
        // device announced on the connection that is up (#341, decision
        // 088): no reconnect and no restart. The share then stays under
        // Pending Shares until the user explicitly accepts it — which
        // honours a manually chosen target.
        //
        // Recorded before the engine is asked, and kept whatever it answers
        // (#343, decision 006): a removal can go ahead after a failed
        // answer — the engine takes the change into its configuration first
        // and then waits for its services, while the bridge waits at most
        // 30 seconds — and an app ended during that wait must not leave a
        // removal on disk without its record. A record for a removal that
        // never landed costs nothing: a configured folder is not offered as
        // a new share.
        userRemovedFolderIDs.insert(id)
        persistUserRemovedFolderIDs()
        // A waiting accept of the share is settled by nothing after this: a
        // poll that read the folder list before the removal would find it
        // landed and lift the record just written, and the automatic pass
        // would take the share the person removed (#341).
        acceptsAwaitingConfirmation.removeValue(forKey: id)
        // If a copy was found in the folder's place, a folder name
        // remembered for its share stops standing for consent: the
        // directory of that name is the copy, and accepting the share into
        // it has to ask (#315, decision 007). The same while a reconcile is
        // still under way: what it is about to find is not known yet, and a
        // question too many costs less than a copy combined unasked. So it
        // goes for a vault refused for an overlap (#330): another vault
        // synced in its folder or around it, and what the folder holds by
        // the time the share is accepted again is not known. So it goes,
        // too, when the engine refused the folder in the vault's place, or
        // could not check it (#329, decision 084), and when nothing is
        // known of the folder's state at the removal: see
        // `removalForgetsConsent(status:)`. Before the engine is asked too,
        // since it only adds a question.
        if foldersWithoutTheirStorage.contains(id)
            || foldersOverlappingAnotherFolder.contains(id)
            || !pathSettlement.settled
            || Self.removalForgetsConsent(status: folderStatuses[id]) {
            ManualShareTargetStore.forgetConsent(forFolder: id)
        }

        let result = bridgeRemoveFolder(id)
        // A folder that is not configured is what the user asked for —
        // after a removal the engine had not confirmed and that has landed
        // since, this is the answer to asking again. Every other answer
        // leaves the folder possibly configured, and what describes it
        // stays (#343).
        guard result == nil || result == SyncBridgeService.folderNotFoundError else { return result }

        folderRemovals += 1
        refreshFolders()
        // The share is pending again by now while a device that shares it
        // is connected (#341): list it at once, not at the next poll. The
        // record above keeps the automatic pass away from it.
        refreshPendingFolders()
        folderStatuses.removeValue(forKey: id)
        // Drop the path mapping so a future folder reusing this ID does not
        // inherit a stale relative path.
        FolderPathReconciler.removeRel(forFolder: id)
        // Nor what the last reconcile found for the folder that had it.
        foldersWithoutTheirStorage.remove(id)
        foldersOverlappingAnotherFolder.remove(id)
        // Forget any #45 auto-pause record so a future folder reusing this
        // ID can be paused again if it collides (removing a colliding vault
        // is the sanctioned recovery; accepting the returning share re-adds
        // it unpaused into its own folder).
        PathCollisionGuard.clearAutoPaused(id)
        // What was kept or reported belongs to the folder that was
        // removed (#270): a later folder with this ID is judged afresh.
        ObsidianVisibility.forget(folderID: id)
        refreshObsidianVisibility()
        return nil
    }

    /// Whether removing a vault in this state drops the consent a folder
    /// name remembered for its share stood for (decision 007). The engine's
    /// refusal of the folder in the vault's place, or of a check it could
    /// not make, says that the folder there is not, or not known to be, the
    /// one the vault synced in (#329, decision 084): a remembered name would
    /// send the share into it unasked, and the copy would be combined with
    /// the vault on every device (#331). Without any status for the folder,
    /// what lies there is not known either. A question too many costs less
    /// than a copy combined unasked; a vault whose state is known and is not
    /// such a refusal keeps its consent (#52).
    nonisolated static func removalForgetsConsent(status: FolderStatusInfo?) -> Bool {
        guard let status else { return true }
        return status.errorReason == "folder_not_its_directory"
            || status.errorReason == "folder_directory_unchecked"
    }

    /// What every place that lists the offered shares says while they could
    /// not be read (#464) — never that nothing is offered.
    static var pendingFoldersUnreadableNote: String {
        L10n.tr("VaultSync could not read the shares offered to this iPhone just now. It tries again in a moment.")
    }

    /// What a tap on a share gets while the offers cannot be read (#464):
    /// nothing is accepted from the rows last read, and it is no failure.
    static var pendingFoldersUnreadableTapNote: String {
        L10n.tr("VaultSync could not read the shares offered to this iPhone just now. Try again in a moment.")
    }

    /// The note shown for a removal the engine has not confirmed yet, or nil
    /// for every other answer of `removeFolder` (#343). It is no failure: the
    /// removal may still land, and the vault is already recorded as removed.
    static func removalNotConfirmedNote(forAnswer answer: String) -> String? {
        guard answer == SyncBridgeService.folderRemovalNotConfirmedError else { return nil }
        return L10n.tr("VaultSync has asked the sync engine to stop syncing this vault on this iPhone, and the engine has not confirmed it yet. If the vault is still listed in a minute, remove it again. If its share is offered again, VaultSync does not accept it by itself.")
    }

    /// The note shown for an accept the engine has not confirmed yet, or nil
    /// for every other answer of `acceptPendingFolder` (#341). It is no
    /// failure: the accept may still land, and the bridge queues no second
    /// accept of the share meanwhile.
    static func acceptNotConfirmedNote(forAnswer answer: String) -> String? {
        guard answer == SyncBridgeService.folderAcceptNotConfirmedError else { return nil }
        return acceptNotConfirmedNote
    }

    /// The note a share whose accept the engine has not confirmed shows, on
    /// its row and in the alert a tap opens, under `acceptNotConfirmedTitle`.
    static var acceptNotConfirmedNote: String {
        L10n.tr("VaultSync has asked the sync engine to sync this vault on this iPhone, and the engine has not confirmed it yet. The vault shows in the list once it has; accepting it again meanwhile changes nothing. If it still waits after a minute, close VaultSync in the app switcher and open it again: the vault is then listed, or it shows again under Pending Shares, where you can accept it.")
    }

    static var acceptNotConfirmedTitle: String {
        L10n.tr("Accept Not Confirmed Yet")
    }

    /// The poll's read whether the bridge still holds an accept in the
    /// engine's queue, off the main actor, or what a test put in its place
    /// (#341).
    nonisolated private static func pollAcceptInFlight(_ folderID: String) -> Bool {
        #if DEBUG
        if let reads = _testPollReads.withLock({ $0 }) { return reads.acceptInFlight(folderID) }
        #endif
        return SyncBridgeService.acceptInFlight(folderID: folderID)
    }

    /// The poll's read of the folder list, off the main actor, or what a
    /// test put in its place (#341).
    nonisolated private static func pollFoldersJSON() -> String {
        #if DEBUG
        if let reads = _testPollReads.withLock({ $0 }) { return reads.foldersJSON() }
        #endif
        return SyncBridgeService.getFoldersJSON()
    }

    /// Whether the bridge still holds an accept of the share in the engine's
    /// queue, or what a test put in its place (#341).
    private func bridgeAcceptInFlight(_ folderID: String) -> Bool {
        #if DEBUG
        if let inFlight = _testAcceptInFlight { return inFlight(folderID) }
        #endif
        return SyncBridgeService.acceptInFlight(folderID: folderID)
    }

    /// The bridge's accept, or what a test put in its place (#341).
    private func bridgeAcceptPendingFolder(_ folderID: String, _ label: String, _ path: String, _ root: String, _ consentedPath: String?) -> String? {
        #if DEBUG
        if let accept = _testAccept { return accept(folderID) }
        #endif
        return SyncBridgeService.acceptPendingFolder(folderID: folderID, label: label, path: path, root: root, consentedPath: consentedPath)
    }

    /// The bridge's removal, or what a test put in its place (#343).
    private func bridgeRemoveFolder(_ id: String) -> String? {
        #if DEBUG
        if let removal = _testRemoval { return removal.bridge(id) }
        #endif
        return SyncBridgeService.removeFolder(id: id)
    }

    /// The bridge's list of offered shares for `refreshPendingFolders`, which
    /// runs after an accept (#464) and after a removal (#341), or what a test
    /// put in its place.
    private func bridgePendingFoldersJSON() -> String {
        #if DEBUG
        if let read = _testPendingRead { return read() }
        #endif
        return SyncBridgeService.getPendingFoldersJSON()
    }

    /// Where the record of removed folders is kept: the standard defaults,
    /// or a test's own (#343). A test's own also take the note that a
    /// pending share was seen, which a removal's refresh writes (#341), so
    /// that no other suite reads it from the standard defaults.
    private var userRemovedRecordDefaults: UserDefaults {
        #if DEBUG
        if let removal = _testRemoval { return removal.defaults }
        #endif
        return .standard
    }

    /// Share a folder with a device.
    func shareFolderWithDevice(folderID: String, deviceID: String) -> String? {
        let result = SyncBridgeService.shareFolderWithDevice(folderID: folderID, deviceID: deviceID)
        if result == nil {
            refreshFolders()
        }
        return result
    }

    /// Unshare a folder from a device.
    func unshareFolderFromDevice(folderID: String, deviceID: String) -> String? {
        let result = SyncBridgeService.unshareFolderFromDevice(folderID: folderID, deviceID: deviceID)
        if result == nil {
            refreshFolders()
        }
        return result
    }

    /// Trigger a rescan of a folder.
    func rescanFolder(id: String) -> String? {
        SyncBridgeService.rescanFolder(folderID: id)
    }

    /// Trigger a foreground sync using the same rescan path as the main UI.
    /// If a sync is already active, ignore the request to keep it idempotent.
    func triggerForegroundSync(folderID: String? = nil) {
        guard !isAnySyncing else {
            logger.info("Ignoring sync request because a sync is already in progress")
            return
        }

        Task {
            await performForegroundSyncRequest(folderID: folderID)
        }
    }

    /// Async variant of `triggerForegroundSync` for callers that want to await
    /// completion — e.g. SwiftUI `.refreshable`, where the spinner should stay
    /// visible until the trigger has actually landed in the bridge.
    func performForegroundSync(folderID: String? = nil) async {
        guard !isAnySyncing else {
            logger.info("Ignoring sync request because a sync is already in progress")
            return
        }
        await performForegroundSyncRequest(folderID: folderID)
    }

    // MARK: - Conflict management

    /// Resolve a conflict file. Returns nil on success.
    func resolveConflict(folderID: String, conflictFileName: String, keepConflict: Bool) -> String? {
        let result = SyncBridgeService.resolveConflict(
            folderID: folderID,
            conflictFileName: conflictFileName,
            keepConflict: keepConflict
        )
        refreshConflictsAfter(result)
        return result
    }

    /// Give a conflict copy whose note no longer exists the note's name
    /// (#604). Returns nil on success, or the bridge's answer.
    func restoreNoteFromConflictCopy(folderID: String, conflictFileName: String) -> String? {
        let result = SyncBridgeService.restoreNoteFromConflictCopy(folderID: folderID, conflictFileName: conflictFileName)
        refreshConflictsAfter(result)
        if result == nil {
            // The watcher may wait: a rescan offers the note to the other
            // devices now. It runs off the main actor and changes nothing shown.
            Task.detached(priority: .userInitiated) { Self.rescanAfterRestore(folderID: folderID) }
        }
        return result
    }

    /// The rescan a restored note asks for; a failure is only logged (#604).
    private nonisolated static func rescanAfterRestore(folderID: String) {
        if bridgeRescanAfterRestore(folderID) != nil {
            logger.error("Rescan after a restored note failed")
        }
    }

    /// The bridge's rescan, or what a test put in its place (#604).
    private nonisolated static func bridgeRescanAfterRestore(_ folderID: String) -> String? {
        #if DEBUG
        if let rescan = _testRescanAfterRestore.withLock({ $0 }) { return rescan(folderID) }
        #endif
        return SyncBridgeService.rescanFolder(folderID: folderID)
    }

    /// Delete a conflict copy whose note no longer exists (#604). Returns nil
    /// on success, or the bridge's answer.
    func deleteConflictCopyOfMissingNote(folderID: String, conflictFileName: String) -> String? {
        let result = SyncBridgeService.deleteConflictCopyOfMissingNote(folderID: folderID, conflictFileName: conflictFileName)
        refreshConflictsAfter(result)
        return result
    }

    /// A refusal changed nothing, but the page that asked was stale: the list
    /// is read again with it (#604).
    private func refreshConflictsAfter(_ answer: String?) {
        if answer == nil || answer.flatMap(SyncBridgeService.ConflictRefusal.init(bridgeAnswer:)) != nil {
            refreshConflicts()
        }
    }

    /// Keep both versions by renaming the conflict file. Returns (nil, newPath) on success, or (error, nil) on failure.
    func keepBothConflict(folderID: String, conflict: ConflictInfo) -> (error: String?, newPath: String?) {
        let result = SyncBridgeService.keepBothConflict(folderID: folderID, conflictFileName: conflict.conflictPath)
        if result == nil {
            refreshConflicts()
            let url = URL(fileURLWithPath: conflict.originalPath)
            let ext = url.pathExtension
            let base = url.deletingPathExtension().path
            let newPath = ext.isEmpty ? "\(base).conflict-\(conflict.deviceShortID)" : "\(base).conflict-\(conflict.deviceShortID).\(ext)"
            return (nil, newPath)
        }
        return (result, nil)
    }

    // MARK: - Pending folder shares

    /// Accept a pending folder offer. Creates the folder locally and shares with offering devices.
    /// `consentedPath` is the one path the user agreed to combine with the
    /// share (#54, #552); the check in the bridge refuses a target that holds
    /// files without it, and any other path with it.
    /// `root` is the selected Obsidian folder: the check in the bridge accepts
    /// only into a direct subfolder of it (#270).
    func acceptPendingFolder(folderID: String, label: String, path: String, root: String, consentedPath: String?) -> String? {
        let result = bridgeAcceptPendingFolder(folderID, label, path, root, consentedPath)
        if result == SyncBridgeService.folderAcceptNotConfirmedError {
            // Still queued in the engine (#341). It lands once the change
            // before it is through, or the engine refuses it; the engine
            // works through its queue while it stops, so it may also be
            // there at the next start. Nothing that only follows a confirmed
            // accept runs until it lands — the record of a removal stays, so
            // the automatic pass leaves the share alone — and the share waits
            // as one whose accept is on its way, which the poll settles.
            // Every caller settles a waiting accept of the share before it
            // asks the bridge, so this entry is a new one.
            waitingAcceptsQueued += 1
            acceptsAwaitingConfirmation[folderID] = WaitingAccept(path: path, root: root, queued: waitingAcceptsQueued)
            refreshFolders()
            refreshPendingFolders()
            return result
        }
        if result == nil {
            acceptsAwaitingConfirmation.removeValue(forKey: folderID)
            finishConfirmedAccept(folderID, path: path, root: root)
        }
        return result
    }

    /// An accept the engine had not confirmed when the bridge's wait ended
    /// (#341): where it is headed, under which selected folder, and which of
    /// the accepts left waiting it is.
    struct WaitingAccept: Equatable, Sendable {
        let path: String
        let root: String
        let queued: Int
    }

    /// What follows a confirmed accept, wherever it was confirmed: by the
    /// bridge's answer, by a tap that finds the accept landed, or by the poll
    /// (#341). One list, so an accept that lands late gets everything an
    /// accept answered in time gets. What the person chose at the tap — a
    /// folder name, recorded as consent for later accepts into that
    /// directory (#52) — is recorded by the in-time path only: a late
    /// landing is not checked against the selected folder (#517), and
    /// consent recorded from it would carry that gap into later accepts.
    private func finishConfirmedAccept(_ folderID: String, path: String, root: String) {
        // An explicit accept supersedes an earlier removal — lift the
        // auto-accept suppression for this folder ID (#52).
        if userRemovedFolderIDs.contains(folderID) {
            userRemovedFolderIDs.remove(folderID)
            persistUserRemovedFolderIDs()
        }
        // Record where this folder lives relative to the Obsidian root so its
        // absolute path can be re-derived after an iOS container change (#25).
        // Derived from the accept's path, not the share name, so the
        // whole-dir and subdirectory cases are both captured correctly. A
        // path that unexpectedly isn't under the root leaves the mapping
        // unset for the next launch's reconcile to backfill, rather than
        // mislabel a subdirectory as the whole directory.
        if let rel = FolderPathReconciler.relativeIfUnder(
            FolderPathReconciler.canonical(path),
            root: FolderPathReconciler.canonical(root)
        ) {
            FolderPathReconciler.setRel(rel, forFolder: folderID)
        }
        // An accepted share is no longer set aside, and a refusal after it
        // is a new situation that may alert again (#95).
        unignorePendingFolder(id: folderID)
        ShareRefusalAlertStore.clear(folderID: folderID)
        refreshFolders()
        refreshObsidianVisibility()
        refreshPendingFolders()
        onAcceptConfirmed?()
        // Trigger a rescan after a short delay to kick-start initial sync.
        // The delay gives Syncthing time to initialize the folder model
        // before we request the scan.
        let id = folderID
        rescanTask?.cancel()
        rescanTask = Task.detached {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            Self.applyDefaultIgnoresIfNeeded(folderID: id)
            _ = SyncBridgeService.rescanFolder(folderID: id)
        }
    }

    /// Where an accept the engine had not confirmed stands now (#341).
    enum AwaitedAccept: Equatable {
        /// No accept of the share is waiting.
        case notAwaited
        /// Still queued in the engine: another accept would only get the
        /// same answer.
        case stillQueued
        /// It landed; what follows a confirmed accept has run.
        case landed
        /// The engine took it and refused it, or a stop lost it: the share
        /// is an ordinary pending one again.
        case gone
    }

    /// Settles a waiting accept of one share before another accept of it
    /// runs: a tap on a share whose accept landed meanwhile is that accept
    /// having worked, and one still queued is told so again (#341).
    func settleAwaitedAccept(_ folderID: String) -> AwaitedAccept {
        guard let waiting = acceptsAwaitingConfirmation[folderID] else { return .notAwaited }
        if bridgeAcceptInFlight(folderID) { return .stillQueued }
        // Nothing suspends between these reads and the settling, so the
        // entry read above is the one settled. A folder list that could not
        // be read decides nothing: the share goes on waiting.
        guard refreshFolders() else { return .stillQueued }
        return settleAcceptsAwaitingConfirmation(
            stillQueued: [],
            captured: [folderID: waiting],
            folderReadApplied: true
        )[folderID] ?? .stillQueued
    }

    /// Settles the waiting accepts in `captured`, whose state in the engine
    /// was read before the folder list: one no longer queued landed if the
    /// folder is configured at the path the accept asked for, and is gone
    /// otherwise. Reading the queue first means a landing between the two
    /// reads is seen as a landing, never as a refusal. Only what still holds
    /// is settled: the folder list read after the queue must have been
    /// applied, and each entry must be the one captured before the reads —
    /// a share settled and accepted again meanwhile waits for an accept this
    /// pass knows nothing of, and a later pass settles it.
    @discardableResult
    func settleAcceptsAwaitingConfirmation(
        stillQueued: Set<String>,
        captured: [String: WaitingAccept],
        folderReadApplied: Bool
    ) -> [String: AwaitedAccept] {
        guard folderReadApplied else { return [:] }
        var outcome: [String: AwaitedAccept] = [:]
        for (id, waiting) in captured where !stillQueued.contains(id) {
            guard acceptsAwaitingConfirmation[id] == waiting else { continue }
            acceptsAwaitingConfirmation.removeValue(forKey: id)
            if folders.contains(where: { $0.id == id && Self.samePath($0.path, waiting.path) }) {
                finishConfirmedAccept(id, path: waiting.path, root: waiting.root)
                outcome[id] = .landed
            } else {
                outcome[id] = .gone
            }
        }
        return outcome
    }

    nonisolated static func samePath(_ a: String, _ b: String) -> Bool {
        URL(fileURLWithPath: a).standardizedFileURL.path == URL(fileURLWithPath: b).standardizedFileURL.path
    }

    // MARK: - Device rename

    /// Rename a peer device.
    func renameDevice(id: String, newName: String) -> String? {
        let result = SyncBridgeService.renameDevice(deviceID: id, newName: newName)
        if result == nil {
            refreshDevices()
        }
        return result
    }

    /// Reset Swift-side state after Syncthing was stopped externally
    /// (e.g., by a BGTask expiration handler). Does NOT call the bridge.
    func resetForRestart() {
        stopPolling()
        engineAttachment += 1
        BackgroundSyncService.lifecycleLock.withLock { $0.releaseForeground() }
        isRunning = false
        deviceID = ""
        devices = []
        disconnectedSince.removeAll()
        engineStartedAt = nil
        folders = []
        folderStatuses = [:]
        conflictFiles = [:]
        pendingFolders = []
        acceptsAwaitingConfirmation = [:]
        pendingFoldersUnreadable = false
        // New generation, same as stop(): the restarted engine's paths count
        // as unsettled until its own reconcile completes (#56).
        pathSettlement.reset()
        foldersWithoutTheirStorage = []
        foldersOverlappingAnotherFolder = []
        obsidianVisibilityFindings = []
        obsidianVisibilityInputs = []
        lastBridgeEventID = 0
        activityDeduplicationCache = [:]
        nextSyntheticEventID = -1
        error = nil
        userError = nil
        engineDeathAutoRestartConsumed = false
    }

    /// The poll loop found the bridge dead under an attached manager — the
    /// residual #60 adoption race or an engine crash. Without this the
    /// manager keeps polling empty JSON and the UI shows "Ready" while
    /// nothing syncs (#61). Transition to a clean stopped state and restart
    /// once per external generation; a second death in the same generation
    /// stays stopped and tells the user, because blind restarts would just
    /// flap a crash-looping engine.
    private func handleEngineDeath(exitReason: String?) {
        guard isRunning else { return }
        // The manager heals a dead engine only while the foreground owns the
        // lifecycle. After the scene released it (it went to the background),
        // a stop is a background handler's own doing — restarting would put
        // two owners on one engine and leave it running in the background
        // with nobody to stop it (#183, decision 040). Detach quietly; the
        // next scene activation attaches again (cold start or adoption).
        let foregroundOwns = BackgroundSyncService.lifecycleLock.withLock { $0.foregroundActive }
        guard foregroundOwns else {
            logger.info("Sync engine stopped while the foreground does not own the lifecycle — detaching without restart")
            resetForRestart()
            return
        }
        let restartAllowed = !engineDeathAutoRestartConsumed
        logger.warning("Sync engine died under an attached manager (autoRestartAllowed=\(restartAllowed)) reason=\(exitReason ?? "", privacy: .private)")

        // Same reset as the scene-activation cold-start path. It also clears
        // engineDeathAutoRestartConsumed, so consume AFTER the reset — the
        // flag must survive into the restarted generation.
        resetForRestart()
        engineDeathAutoRestartConsumed = true

        guard restartAllowed else {
            userError = SyncUserError(
                category: .syncthingNotRunning,
                title: L10n.tr("Sync Engine Stopped"),
                message: L10n.tr("The sync engine stopped unexpectedly."),
                remediation: L10n.tr("Close and reopen VaultSync to restart syncing."),
                technicalDetails: exitReason
            )
            return
        }

        Task {
            await start()
            // Reconcile against the last known root so accept decisions do
            // not stay held until the next scene cycle (decision 008): a
            // restarted engine with no completed reconcile would park every
            // share accept indefinitely, because a scene return over a
            // running engine (`alreadyAttached`) never fires one.
            reconcileFolderPaths(obsidianRoot: lastReconcileObsidianRoot)
        }
    }

    // MARK: - Default ignore patterns

    /// Apply default .stignore patterns for an Obsidian vault folder.
    ///
    /// Delegates the read-merge-write to the Go bridge's `EnsureDefaultIgnores`,
    /// which distinguishes "no .stignore yet" (safe to create) from "could not
    /// read .stignore" (transient error) and aborts on the latter. A naive
    /// Swift-side read could see a momentary empty/unreadable result and
    /// overwrite a populated `.stignore` with just the defaults — this avoids
    /// that data-loss path entirely.
    /// A vault whose folder was moved or deleted, or no longer holds its
    /// marker, is refused there and in the engine, at the path the folder
    /// has at the moment of the write: nothing is made at its old place
    /// (#371, decision 069). The refusal is only logged.
    /// `nonisolated` so callers can run the bridge read-merge-write off the main
    /// actor — it touches no main-actor state, only the bridge and the logger.
    /// Not private: `Issue371DefaultIgnoresTests` runs it against the engine.
    nonisolated static func applyDefaultIgnoresIfNeeded(folderID: String) {
        guard let data = try? JSONEncoder().encode(defaultIgnorePatterns),
              let json = String(data: data, encoding: .utf8) else { return }

        // The Go merge is its own read-modify-write: same lock as every
        // Swift-side edit of the file (#184).
        let mergeError = ignoreRulesLock.withLockUnchecked {
            SyncBridgeService.ensureDefaultIgnores(folderID: folderID, defaultsJSON: json)
        }
        if mergeError != nil {
            logger.warning("Failed to ensure default ignore rules")
        }
    }

    // MARK: - Private

    private func startPolling() {
        pollTask = Task {
            // Immediate initial refresh so state is available without waiting
            // for the first poll interval (prevents empty device list after restart).
            await pollBridgeState()

            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                await pollBridgeState()
            }
        }
    }

    /// Run bridge calls off the main thread, then update @MainActor properties.
    private func pollBridgeState() async {
        let currentEventCursor = lastBridgeEventID
        // Captured before the reads: what this poll settles is what it read
        // about (#341).
        let awaitedAccepts = acceptsAwaitingConfirmation
        let attachment = engineAttachment
        let refreshesBeforeRead = pendingFolderRefreshes
        let removalsBeforeRead = folderRemovals
        // The sixth element is the generation of the engine that answered
        // the whole folder read, zero when no one engine did (#477); the
        // seventh the waiting accepts that engine still held (#341).
        let snapshot: (String, String, PendingFolderRead, String, FolderRead, Int64, Set<String>)? = await Task.detached { () -> (String, String, PendingFolderRead, String, FolderRead, Int64, Set<String>)? in
            // Taken before anything is read: a background outcome seen
            // after this moment is not answered by this poll (#210).
            let readStartedAt = SyncthingManager.monotonicNow()
            // A dead bridge under an attached manager — the residual adoption
            // race from #60 (a background stop that passed its lock re-read
            // just before the foreground claimed) or an engine crash — must
            // never poll empty JSON into a healthy-looking "Ready" display
            // (#61). Detect it here, before decoding.
            guard SyncBridgeService.isRunning() else { return nil }
            #if DEBUG
            SyncthingManager._testAfterPollCheck.withLock { $0 }?()
            #endif
            // The bracket holds the device list too: it is applied only
            // with the folder list (#477). And the queue: read before the
            // folder list (#341), an accept the engine takes between the two
            // reads then shows as landed, never as refused.
            let generationBeforeFolders = SyncBridgeService.eventStreamGeneration()
            let stillQueued = Set(awaitedAccepts.keys.filter { SyncthingManager.pollAcceptInFlight($0) })
            let devicesJSON = SyncBridgeService.getDevicesJSON()
            let foldersJSON = SyncthingManager.pollFoldersJSON()
            let generationAfterFolders = SyncBridgeService.eventStreamGeneration()
            // The engine can stop between the check above and this read —
            // a background run ends, or the engine exits (#464).
            let pendingJSON = SyncBridgeService.getPendingFoldersJSON()
            let pendingRead = SyncthingManager.pendingFolderRead(
                generationBefore: generationAfterFolders,
                json: pendingJSON,
                generationAfter: SyncBridgeService.eventStreamGeneration()
            )
            let eventsJSON = SyncBridgeService.getEventsSince(lastID: currentEventCursor)
            let folderRead = FolderRead(
                startedAt: readStartedAt,
                // Zero while no engine runs; equal values mean one and the
                // same engine was up for the whole folder read.
                engineRunningAcrossRead: generationBeforeFolders != 0
                    && generationBeforeFolders == generationAfterFolders
            )
            return (
                devicesJSON, foldersJSON, pendingRead, eventsJSON, folderRead,
                folderRead.engineRunningAcrossRead ? generationBeforeFolders : 0,
                stillQueued
            )
        }.value

        guard let snapshot else {
            // Read the bridge's exit reason off the main actor, before the
            // restart clears it (#181).
            let exitReason = await Task.detached { SyncBridgeService.engineExitReason() }.value
            handleEngineDeath(exitReason: exitReason)
            return
        }
        // A stop or a reset since this poll began cleared what the manager
        // shows; what the poll read describes the engine before it and
        // applies nothing (#477, decision 039).
        guard attachment == engineAttachment else { return }

        // Decode on main — lightweight after the bridge calls are done.
        // Folders must be applied before devices so applyDeviceList sees the
        // current required-device set when reconciling disconnectedSince.
        // A removal since the poll began read the list again once the
        // vault was gone: this older list is not applied (#341).
        let folderReadApplied = removalsBeforeRead == folderRemovals && applyFolderRead(
            json: snapshot.1,
            readStartedAt: snapshot.4.startedAt,
            engineRunningAcrossRead: snapshot.4.engineRunningAcrossRead
        )
        if folderReadApplied {
            refreshObsidianVisibilityIfInputsChanged()
        }
        // A stopped engine lists no devices; beside the vaults kept above,
        // every device they sync with would read as gone from the
        // configuration (`disconnectedRequiredDeviceIDs`) (#477).
        if snapshot.4.engineRunningAcrossRead,
           let data = snapshot.0.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([DeviceInfo].self, from: data) {
            applyDeviceList(decoded)
        }

        // One-time check: apply default .stignore patterns for existing folders.
        if !hasAppliedStartupIgnores && !folders.isEmpty {
            hasAppliedStartupIgnores = true
            let folderIDs = folders.map(\.id)
            Task.detached {
                try? await Task.sleep(for: .seconds(3))
                for id in folderIDs {
                    Self.applyDefaultIgnoresIfNeeded(folderID: id)
                }
            }
        }

        applyPolledPendingFolderRead(snapshot.2, attachment: attachment, refreshesBeforeRead: refreshesBeforeRead)
        settleAcceptsAwaitingConfirmation(
            stillQueued: snapshot.6,
            captured: awaitedAccepts,
            // One engine answered the folder list this poll applied, the one
            // that held the accepts read just before it.
            folderReadApplied: folderReadApplied && snapshot.4.engineRunningAcrossRead
        )

        let bridgeEvents = decodeBridgeEvents(snapshot.3)
        if let latestEventID = bridgeEvents.map(\.id).max() {
            lastBridgeEventID = max(lastBridgeEventID, latestEventID)
        }

        let folderNameByID = Dictionary(
            uniqueKeysWithValues: folders.map { folder in
                let displayName = folder.label.isEmpty ? folder.id : folder.label
                return (folder.id, displayName)
            }
        )
        let deviceNameByID = Dictionary(
            uniqueKeysWithValues: devices.map { device in
                let displayName = device.name.isEmpty ? shortDeviceID(device.deviceID) : device.name
                return (device.deviceID, displayName)
            }
        )
        appendActivityEvents(
            bridgeEvents,
            folderNamesByID: folderNameByID,
            deviceNamesByID: deviceNameByID
        )

        // Folder statuses + conflicts need the current folder list. They
        // count only when the engine that answered the folder list answered
        // them too, start to end: a stopped engine answers no status and no
        // conflicts, and the saved last sync of each vault, the conflict
        // baseline and the widget would follow that (#477, decision 039).
        let currentFolders = folders
        let folderGeneration = snapshot.5
        let statusSnapshot: ([String: FolderStatusInfo], [String: Data])? = await Task.detached {
            let generationBefore = SyncBridgeService.eventStreamGeneration()
            guard generationBefore != 0, generationBefore == folderGeneration else { return nil }
            #if DEBUG
            SyncthingManager._testInPollStatusRead.withLock { $0 }?()
            #endif
            var statuses: [String: FolderStatusInfo] = [:]
            var conflicts: [String: Data] = [:]
            for folder in currentFolders {
                if let status = SyncBridgeService.getFolderStatus(folderID: folder.id) {
                    statuses[folder.id] = FolderStatusInfo(payload: status)
                }
                let cJSON = SyncBridgeService.getConflictFilesJSON(folderID: folder.id)
                if let d = cJSON.data(using: .utf8) {
                    conflicts[folder.id] = d
                }
            }
            guard SyncBridgeService.eventStreamGeneration() == generationBefore else { return nil }
            return (statuses, conflicts)
        }.value
        guard attachment == engineAttachment else { return }
        guard let statusSnapshot else {
            // The folder list applied above may have retired the background
            // warning (#210): the widget follows it in this pass, beside the
            // states and conflicts last read, which the app shows too
            // (decision 012).
            writeWidgetSnapshotIfNeeded()
            return
        }

        let previousStatuses = folderStatuses
        let newStatuses = statusSnapshot.0
        updateWidgetSyncMetrics(previousStatuses: previousStatuses, newStatuses: newStatuses)
        updateSyncHistory(
            newStatuses: newStatuses,
            activeFolderIDs: Set(currentFolders.map(\.id)),
            foldersWithConnectedPeer: Self.foldersWithConnectedPeer(
                folders: currentFolders,
                connectedDeviceIDs: Set(devices.filter(\.connected).map(\.deviceID))
            )
        )
        folderStatuses = newStatuses
        refreshObsidianVisibilityIfInputsChanged()

        var newConflicts: [String: [ConflictInfo]] = [:]
        for (id, data) in statusSnapshot.1 {
            if let decoded = try? JSONDecoder().decode([ConflictInfo].self, from: data), !decoded.isEmpty {
                newConflicts[id] = decoded
            }
        }
        conflictFiles = newConflicts
        BackgroundSyncService.reconcileConflictNotificationBaseline(currentCount: unresolvedConflictCount)
        writeWidgetSnapshotIfNeeded()
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        rescanTask?.cancel()
        rescanTask = nil
    }

    private func refreshBackgroundSyncOutcome() {
        guard let outcome = BackgroundSyncService.lastSyncOutcome() else { return }
        guard outcome != lastBackgroundSyncOutcome else { return }
        adoptBackgroundOutcome(outcome)
        appendBackgroundSyncActivityIfNeeded(outcome, force: false)
    }

    /// Take a new background outcome. The run that recorded it also wrote the
    /// widget snapshot, behind this manager's back (`completeSync`), so the
    /// manager's record of its own last write no longer describes what the
    /// widget shows: forget it, or the next write — "synced" again once a
    /// fresh read retires the warning (#210) — would be skipped as unchanged
    /// and leave the run's amber standing.
    private func adoptBackgroundOutcome(_ outcome: BackgroundSyncService.SyncOutcome?) {
        lastBackgroundSyncOutcome = outcome
        backgroundOutcomeSeenAt = Self.monotonicNow()
        lastWrittenWidgetSnapshot = nil
    }

    private func appendBackgroundSyncActivityIfNeeded(
        _ outcome: BackgroundSyncService.SyncOutcome,
        force: Bool
    ) {
        if !force, let lastDate = lastBackgroundOutcomeEventDate, outcome.timestamp <= lastDate {
            return
        }
        lastBackgroundOutcomeEventDate = outcome.timestamp

        guard outcome.result.shouldSurfaceIssue else { return }

        let trigger = localizedTriggerReason(outcome.triggerReason)
        let title = L10n.fmt("%@ (%@)", outcome.result.issueTitle, trigger)
        let detail = outcome.detail ?? outcome.result.issueMessage
        let item = SyncEventItem(
            id: nextSyntheticID(),
            kind: .summary,
            date: outcome.timestamp,
            title: title,
            detail: detail,
            folderID: nil,
            deviceID: nil,
            filePath: nil
        )

        guard !isDuplicateActivity(item) else { return }
        syncActivity = Array(
            (syncActivity + [item])
                .sorted { lhs, rhs in
                    if lhs.date == rhs.date {
                        return lhs.id > rhs.id
                    }
                    return lhs.date > rhs.date
                }
                .prefix(Self.maxSyncActivityItems)
        )
    }

    /// Apply a new device list AND update the disconnected-since tracking
    /// dictionary. Single entry point for both `pollBridgeState` and
    /// `refreshDevices` so the timestamp accounting can't drift.
    private func applyDeviceList(_ newDevices: [DeviceInfo]) {
        devices = Self.devicesInDisplayOrder(newDevices)

        let nowDate = now()

        // Insert timestamps for newly-disconnected devices; clear them for
        // connected ones. All devices are tracked (the Devices tab needs the
        // per-device grace state); the required-device filter is applied by
        // the computed warning properties.
        for d in newDevices {
            if !d.connected {
                if disconnectedSince[d.deviceID] == nil {
                    disconnectedSince[d.deviceID] = nowDate
                }
            } else {
                disconnectedSince.removeValue(forKey: d.deviceID)
            }
        }

        // Drop entries for device IDs no longer present in the device list
        // (peer removed from config). Otherwise the dictionary leaks.
        let presentIDs = Set(newDevices.map(\.deviceID))
        disconnectedSince = disconnectedSince.filter { presentIDs.contains($0.key) }
    }

    private func refreshDevices() {
        let json = SyncBridgeService.getDevicesJSON()
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([DeviceInfo].self, from: data) else {
            return
        }
        applyDeviceList(decoded)
    }

    /// When the poll read the folder list, and whether one engine ran for
    /// the whole read (#210).
    private struct FolderRead: Sendable {
        /// On the monotonic clock (`monotonicNow`).
        let startedAt: TimeInterval
        let engineRunningAcrossRead: Bool
    }

    /// Whether a folder read shows a background "no vaults" outcome to be
    /// over (#210, decision 064). Pure, so the rule is pinned by tests. All
    /// of it must hold: the outcome is the no-vaults one (every other
    /// failure says something a folder list cannot answer); one engine ran
    /// across the read, so the list is that engine's configuration and not
    /// the bridge's empty answer for a stopped one (`GetFoldersJSON`
    /// returns `[]` unless the engine is up with its config loaded); the
    /// list holds a vault; and the read began after this process first held
    /// the outcome — on the monotonic clock, so a wall clock set back cannot
    /// keep the two apart — which makes it newer than what the background
    /// run saw. A cached list never comes here — only a bridge read does.
    nonisolated static func freshFolderReadResolves(
        outcome: BackgroundSyncService.SyncOutcome,
        outcomeSeenAt: TimeInterval,
        readStartedAt: TimeInterval,
        engineRunningAcrossRead: Bool,
        folderCount: Int
    ) -> Bool {
        outcome.result == .noFoldersConfigured
            && engineRunningAcrossRead
            && folderCount > 0
            && readStartedAt > outcomeSeenAt
    }

    /// Apply a folder list just read from the bridge — by the poll or by
    /// `refreshFolders`. A list that no one engine answered for the whole
    /// read changes nothing: a stopped engine answers `[]`, and the poll
    /// would cut every vault's saved last sync to it (#477, decision 039).
    /// Nor does an unreadable list — neither the folders nor the background
    /// warning; returns whether the list was applied. In the poll it runs
    /// before the widget write, so the widget follows a retired warning in
    /// the same pass (decision 012) — also when the poll's read of the
    /// states and conflicts is not applied, which writes the widget from
    /// the states last read.
    @discardableResult
    private func applyFolderRead(json: String, readStartedAt: TimeInterval, engineRunningAcrossRead: Bool) -> Bool {
        guard engineRunningAcrossRead,
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([FolderInfo].self, from: data) else {
            return false
        }
        folders = Self.foldersInDisplayOrder(decoded)

        // The `!=` keeps the log to the one read that retires the outcome,
        // not one line every poll after it.
        if let outcome = lastBackgroundSyncOutcome,
           outcome != retiredBackgroundOutcome,
           Self.freshFolderReadResolves(
               outcome: outcome,
               outcomeSeenAt: backgroundOutcomeSeenAt,
               readStartedAt: readStartedAt,
               engineRunningAcrossRead: engineRunningAcrossRead,
               folderCount: decoded.count
           ) {
            retiredBackgroundOutcome = outcome
            logger.info("A fresh folder read lists \(decoded.count) vault(s): the background no-vaults warning is retired (#210)")
        }
        return true
    }

    /// Reads the folder list and applies it; false when it could not be
    /// decoded and the earlier list stands.
    @discardableResult
    private func refreshFolders() -> Bool {
        let readStartedAt = Self.monotonicNow()
        #if DEBUG
        // A test's folder list stands for one engine's whole answer (#341).
        if let read = _testFolderRead {
            return applyFolderRead(json: read(), readStartedAt: readStartedAt, engineRunningAcrossRead: true)
        }
        #endif
        let generationBefore = SyncBridgeService.eventStreamGeneration()
        let json = SyncBridgeService.getFoldersJSON()
        let generationAfter = SyncBridgeService.eventStreamGeneration()
        return applyFolderRead(
            json: json,
            readStartedAt: readStartedAt,
            engineRunningAcrossRead: generationBefore != 0 && generationBefore == generationAfter
        )
    }

    private func refreshConflicts() {
        applyConflictSnapshot(Self.conflictSnapshot(folderIDs: folders.map(\.id)))
    }

    /// The conflict cache for the given folders, read through the bridge.
    /// Pure bridge work, callable off the main actor (#184). Nil unless one
    /// engine ran for the whole read: a stopped engine answers every folder
    /// with no conflicts (#477, decision 039).
    private nonisolated static func conflictSnapshot(folderIDs: [String]) -> [String: [ConflictInfo]]? {
        let generationBefore = SyncBridgeService.eventStreamGeneration()
        guard generationBefore != 0 else { return nil }
        #if DEBUG
        SyncthingManager._testInConflictRead.withLock { $0 }?()
        #endif
        var allConflicts: [String: [ConflictInfo]] = [:]
        for folderID in folderIDs {
            let json = SyncBridgeService.getConflictFilesJSON(folderID: folderID)
            guard let data = json.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([ConflictInfo].self, from: data) else {
                continue
            }
            if !decoded.isEmpty {
                allConflicts[folderID] = decoded
            }
        }
        guard SyncBridgeService.eventStreamGeneration() == generationBefore else { return nil }
        return allConflicts
    }

    /// A read no one engine answered changes neither the cache nor the
    /// conflict baseline (#477).
    private func applyConflictSnapshot(_ snapshot: [String: [ConflictInfo]]?) {
        guard let snapshot else { return }
        conflictFiles = snapshot
        BackgroundSyncService.reconcileConflictNotificationBaseline(currentCount: unresolvedConflictCount)
    }

    private func refreshPendingFolders() {
        let generationBefore = SyncBridgeService.eventStreamGeneration()
        let json = bridgePendingFoldersJSON()
        let generationAfter = SyncBridgeService.eventStreamGeneration()
        let read = Self.pendingFolderRead(generationBefore: generationBefore, json: json, generationAfter: generationAfter)
        // Only a list is newer than what a poll under way read: a read no
        // one engine answered, or one it could not read, changes nothing
        // the poll's read could undo (#341).
        if case .list = read {
            pendingFolderRefreshes += 1
        }
        applyPendingFolderRead(read, attachment: engineAttachment)
    }

    /// What one read of the offered shares found (#464, decision 039).
    enum PendingFolderRead: Equatable, Sendable {
        /// The list, read in full by one engine that ran for the whole read.
        case list([PendingFolderInfo])
        /// That engine could not read its offers.
        case unreadable
        /// No one engine ran for the whole read: nothing is known.
        case noEngine
    }

    /// What a read of the offered shares found, from the engine's
    /// generation read before and after it (#464). Only an answer of one
    /// engine that ran for the whole read counts — the same generation, not
    /// zero, on both sides — and of that only a list is the list: the bridge
    /// answers a stopped engine and a failed read with an error. The check
    /// also holds an empty list apart that was read while an engine stopped
    /// or started. Pure, so the rule is pinned by tests.
    nonisolated static func pendingFolderRead(
        generationBefore: Int64,
        json: String,
        generationAfter: Int64
    ) -> PendingFolderRead {
        guard generationBefore != 0, generationBefore == generationAfter else { return .noEngine }
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([PendingFolderInfo].self, from: data) else {
            return .unreadable
        }
        return .list(decoded)
    }

    /// Apply the poll's read of the offered shares, unless
    /// `refreshPendingFolders` read them since the poll began: that read is
    /// the newer one (#341). The next poll reads again.
    private func applyPolledPendingFolderRead(_ read: PendingFolderRead, attachment: Int, refreshesBeforeRead: Int) {
        guard refreshesBeforeRead == pendingFolderRefreshes else { return }
        applyPendingFolderRead(read, attachment: attachment)
    }

    /// Apply a read of the offered shares — the poll's or
    /// `refreshPendingFolders` — taken while `attachment` was this manager's
    /// engine attachment (#464, decision 039). Only a list changes the list,
    /// and only a list cuts the record of shares set aside with "Ignore for
    /// Now": a share no longer in it is taken by the automatic accept once
    /// it is listed again. An unreadable list keeps both and says so; a read
    /// no one engine answered changes nothing; and a poll's read that began
    /// before a stop or a reset is not applied after it, whatever it found.
    /// The refresh reads and applies in one step on the main actor, so no
    /// stop or reset comes between.
    private func applyPendingFolderRead(_ read: PendingFolderRead, attachment: Int) {
        guard attachment == engineAttachment else { return }
        switch read {
        case .list(let decoded):
            if pendingFoldersUnreadable {
                pendingFoldersUnreadable = false
                logger.info("The offered shares can be read again (#464)")
            }
            pendingFolders = Self.pendingFoldersInDisplayOrder(decoded)
            if !decoded.isEmpty {
                markPendingShareSeen()
            }
            pruneIgnoredPendingFolders(availableFolderIDs: Set(decoded.map(\.id)))
        case .unreadable:
            // Said only while the poll runs and reads again: a manager that
            // does not poll has nothing that would end the notice.
            if isRunning, !pendingFoldersUnreadable {
                pendingFoldersUnreadable = true
                logger.warning("The offered shares could not be read: the list and the shares set aside stay as they were (#464)")
            }
        case .noEngine:
            break
        }
    }

    private func decodeBridgeEvents(_ json: String) -> [BridgeEventInfo] {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([BridgeEventInfo].self, from: data) else {
            return []
        }
        return decoded
    }

    private func appendActivityEvents(
        _ bridgeEvents: [BridgeEventInfo],
        folderNamesByID: [String: String],
        deviceNamesByID: [String: String]
    ) {
        guard !bridgeEvents.isEmpty else { return }

        var nextItems = syncActivity
        var emittedFileEventsByFolder: [String: Int] = [:]
        var suppressedFileEventsByFolder: [String: Int] = [:]
        let now = Date()

        for event in bridgeEvents {
            guard event.relevant ?? true else { continue }
            guard let item = makeSyncEventItem(
                from: event,
                folderNamesByID: folderNamesByID,
                deviceNamesByID: deviceNamesByID
            ) else {
                continue
            }

            if item.kind == .fileSynced {
                let bucket = item.folderID ?? "unknown"
                if emittedFileEventsByFolder[bucket, default: 0] >= Self.maxFileEventsPerFolderPerPoll {
                    suppressedFileEventsByFolder[bucket, default: 0] += 1
                    beginWidgetSyncSessionIfNeeded(startDate: item.date)
                    activeWidgetSyncFilesSynced += 1
                    continue
                }
                emittedFileEventsByFolder[bucket, default: 0] += 1
            }

            if isDuplicateActivity(item) {
                continue
            }

            if item.kind == .fileSynced {
                beginWidgetSyncSessionIfNeeded(startDate: item.date)
                activeWidgetSyncFilesSynced += 1
            }

            nextItems.append(item)
        }

        if !suppressedFileEventsByFolder.isEmpty {
            for (folderID, count) in suppressedFileEventsByFolder.sorted(by: { $0.key < $1.key }) where count > 0 {
                let folderName = displayFolderName(folderID, folderNamesByID: folderNamesByID)
                let summaryTitle = count == 1
                    ? L10n.fmt("1 additional file synced in %@", folderName)
                    : L10n.fmt("%d additional files synced in %@", count, folderName)
                let summary = SyncEventItem(
                    id: nextSyntheticID(),
                    kind: .summary,
                    date: now,
                    title: summaryTitle,
                    detail: L10n.tr("Timeline updates were rate-limited to keep activity readable."),
                    folderID: folderID,
                    deviceID: nil,
                    filePath: nil
                )
                if !isDuplicateActivity(summary) {
                    nextItems.append(summary)
                }
            }
        }

        syncActivity = Array(
            nextItems
                .sorted { lhs, rhs in
                    if lhs.date == rhs.date {
                        return lhs.id > rhs.id
                    }
                    return lhs.date > rhs.date
                }
                .prefix(Self.maxSyncActivityItems)
        )
        pruneActivityDeduplicationCache(referenceDate: now)
    }

    private func makeSyncEventItem(
        from event: BridgeEventInfo,
        folderNamesByID: [String: String],
        deviceNamesByID: [String: String]
    ) -> SyncEventItem? {
        let data = event.data ?? [:]
        let timestamp = parseBridgeDate(event.time) ?? Date()

        switch event.type {
        case "StateChanged":
            let folderID = data["folder"]
            let folderName = displayFolderName(folderID, folderNamesByID: folderNamesByID)
            let fromState = data["from"]?.lowercased() ?? ""
            let toState = data["to"]?.lowercased() ?? ""

            if toState == "scanning", fromState != "scanning" {
                return SyncEventItem(
                    id: event.id,
                    kind: .scanStarted,
                    date: timestamp,
                    title: L10n.fmt("Scanning started in %@", folderName),
                    detail: L10n.tr("Syncthing is scanning local changes."),
                    folderID: folderID,
                    deviceID: nil,
                    filePath: nil
                )
            }
            if fromState == "scanning", toState == "idle" {
                return SyncEventItem(
                    id: event.id,
                    kind: .scanCompleted,
                    date: timestamp,
                    title: L10n.fmt("Scanning completed in %@", folderName),
                    detail: L10n.tr("The folder scan finished successfully."),
                    folderID: folderID,
                    deviceID: nil,
                    filePath: nil
                )
            }
            if toState == "syncing", fromState != "syncing" {
                return SyncEventItem(
                    id: event.id,
                    kind: .syncStarted,
                    date: timestamp,
                    title: L10n.fmt("Sync started in %@", folderName),
                    detail: L10n.tr("Files are being synchronized with peers."),
                    folderID: folderID,
                    deviceID: nil,
                    filePath: nil
                )
            }
            if fromState == "syncing", toState == "idle" {
                return SyncEventItem(
                    id: event.id,
                    kind: .syncCompleted,
                    date: timestamp,
                    title: L10n.fmt("Sync completed in %@", folderName),
                    detail: L10n.tr("Folder reached idle state after syncing."),
                    folderID: folderID,
                    deviceID: nil,
                    filePath: nil
                )
            }
            if toState == "error" || (data["error"]?.isEmpty == false) {
                return SyncEventItem(
                    id: event.id,
                    kind: .folderError,
                    date: timestamp,
                    title: L10n.fmt("Sync error in %@", folderName),
                    detail: data["error"] ?? L10n.tr("Folder entered an error state."),
                    folderID: folderID,
                    deviceID: nil,
                    filePath: nil
                )
            }
            return nil

        case "ItemFinished":
            guard let folderID = data["folder"],
                  let itemPath = data["item"],
                  !itemPath.isEmpty else {
                return nil
            }
            let folderName = displayFolderName(folderID, folderNamesByID: folderNamesByID)
            if let errorMessage = data["error"], !errorMessage.isEmpty {
                return SyncEventItem(
                    id: event.id,
                    kind: .fileError,
                    date: timestamp,
                    title: L10n.fmt("Failed to sync file in %@", folderName),
                    detail: L10n.fmt("%@: %@", itemPath, errorMessage),
                    folderID: folderID,
                    deviceID: nil,
                    filePath: itemPath
                )
            }
            return SyncEventItem(
                id: event.id,
                kind: .fileSynced,
                date: timestamp,
                title: L10n.fmt("File synced in %@", folderName),
                detail: itemPath,
                folderID: folderID,
                deviceID: nil,
                filePath: itemPath
            )

        case "DeviceConnected":
            let deviceID = data["id"]
            let deviceName = displayDeviceName(deviceID, deviceNamesByID: deviceNamesByID)
            return SyncEventItem(
                id: event.id,
                kind: .deviceConnected,
                date: timestamp,
                title: L10n.fmt("%@ connected", deviceName),
                detail: data["addr"] ?? L10n.tr("Peer connection is active."),
                folderID: nil,
                deviceID: deviceID,
                filePath: nil
            )

        case "DeviceDisconnected":
            let deviceID = data["id"]
            let deviceName = displayDeviceName(deviceID, deviceNamesByID: deviceNamesByID)
            return SyncEventItem(
                id: event.id,
                kind: .deviceDisconnected,
                date: timestamp,
                title: L10n.fmt("%@ disconnected", deviceName),
                detail: data["error"] ?? L10n.tr("Connection to peer was closed."),
                folderID: nil,
                deviceID: deviceID,
                filePath: nil
            )

        case "FolderErrors":
            let folderID = data["folder"]
            let folderName = displayFolderName(folderID, folderNamesByID: folderNamesByID)
            let message = data["message"] ?? L10n.tr("Folder reported an error.")
            let detail: String
            if let path = data["path"], !path.isEmpty {
                detail = L10n.fmt("%@: %@", path, message)
            } else {
                detail = message
            }

            return SyncEventItem(
                id: event.id,
                kind: .folderError,
                date: timestamp,
                title: L10n.fmt("Folder error in %@", folderName),
                detail: detail,
                folderID: folderID,
                deviceID: nil,
                filePath: data["path"]
            )

        default:
            return nil
        }
    }

    private func isDuplicateActivity(_ item: SyncEventItem) -> Bool {
        let fingerprint = [
            item.kind.rawValue,
            item.folderID ?? "",
            item.deviceID ?? "",
            item.filePath ?? "",
            item.title,
            item.detail
        ].joined(separator: "|")

        if let previous = activityDeduplicationCache[fingerprint],
           item.date.timeIntervalSince(previous) < 2 {
            return true
        }

        activityDeduplicationCache[fingerprint] = item.date
        return false
    }

    private func pruneActivityDeduplicationCache(referenceDate: Date) {
        let cutoff = referenceDate.addingTimeInterval(-180)
        activityDeduplicationCache = activityDeduplicationCache.filter { $0.value >= cutoff }
    }

    private func nextSyntheticID() -> Int {
        defer { nextSyntheticEventID -= 1 }
        return nextSyntheticEventID
    }

    private func parseBridgeDate(_ value: String) -> Date? {
        SyncBridgeService.parseBridgeTimestamp(value)
    }

    private func displayFolderName(
        _ folderID: String?,
        folderNamesByID: [String: String]
    ) -> String {
        guard let folderID, !folderID.isEmpty else { return L10n.tr("Unknown Folder") }
        return folderNamesByID[folderID] ?? folderID
    }

    private func displayDeviceName(
        _ deviceID: String?,
        deviceNamesByID: [String: String]
    ) -> String {
        guard let deviceID, !deviceID.isEmpty else { return L10n.tr("Unknown Device") }
        return deviceNamesByID[deviceID] ?? shortDeviceID(deviceID)
    }

    private func localizedTriggerReason(_ reason: String) -> String {
        switch reason {
        case "silent-push":
            return L10n.tr("Silent Push")
        case "app-refresh":
            return L10n.tr("App Refresh")
        default:
            return reason.replacingOccurrences(of: "-", with: " ").capitalized
        }
    }

    private func shortDeviceID(_ deviceID: String) -> String {
        let firstGroup = deviceID.split(separator: "-").first.map(String.init)
        if let firstGroup, !firstGroup.isEmpty {
            return firstGroup
        }
        return String(deviceID.prefix(7))
    }

    private func updateSyncHistory(
        newStatuses: [String: FolderStatusInfo],
        activeFolderIDs: Set<String>,
        foldersWithConnectedPeer: Set<String>
    ) {
        var didChange = false

        for (folderID, status) in newStatuses {
            let previousState = previousFolderStates[folderID]
            let hasConnectedPeer = foldersWithConnectedPeer.contains(folderID)

            if Self.didTransitionToSuccessfulIdle(
                previousState: previousState,
                status: status,
                hasConnectedPeer: hasConnectedPeer
            ) {
                if upsertLastSyncDate(folderID: folderID, date: Date()) {
                    didChange = true
                }
            }

            if Self.shouldTreatIdleStateAsSuccess(
                status: status,
                stateChangedAt: parseBridgeDate(status.stateChanged),
                existingDate: lastSyncTimeByFolder[folderID],
                hasConnectedPeer: hasConnectedPeer
            ),
               let changedAt = parseBridgeDate(status.stateChanged),
               upsertLastSyncDate(folderID: folderID, date: changedAt) {
                didChange = true
            }

            previousFolderStates[folderID] = status.state
        }

        let filtered = lastSyncTimeByFolder.filter { activeFolderIDs.contains($0.key) }
        if filtered.count != lastSyncTimeByFolder.count {
            lastSyncTimeByFolder = filtered
            didChange = true
        }

        if let latestFolderSync = lastSyncTimeByFolder.values.max(),
           latestFolderSync > (lastSyncTime ?? .distantPast) {
            lastSyncTime = latestFolderSync
            didChange = true
        }

        if didChange {
            persistSyncHistory()
        }
    }

    /// Pure core of the "a sync just completed" rule (#94): an active-to-idle
    /// transition with nothing left to fetch only counts as a sync while a
    /// remote peer sharing the folder is connected. Without that evidence a
    /// freshly accepted, still-empty folder satisfies needFiles == 0 after its
    /// first local scan even though no remote index ever arrived — and the app
    /// would claim success in exactly the moment a stall needs surfacing.
    nonisolated static func didTransitionToSuccessfulIdle(
        previousState: String?,
        status: FolderStatusInfo,
        hasConnectedPeer: Bool
    ) -> Bool {
        guard let previousState else { return false }
        let wasActive = previousState == "syncing" || previousState == "scanning"
        guard wasActive, status.state == "idle" else { return false }
        guard hasConnectedPeer else { return false }
        return status.needFiles == 0 && status.errorMessage == nil
    }

    /// Pure core of the idle-backfill rule (#94): same peer-evidence bar as the
    /// transition detector. Skipping the backfill while no peer is connected
    /// only under-records — persisted history keeps the last real sync date,
    /// so the header degrades to the honest stale warning instead of lying.
    nonisolated static func shouldTreatIdleStateAsSuccess(
        status: FolderStatusInfo,
        stateChangedAt: Date?,
        existingDate: Date?,
        hasConnectedPeer: Bool
    ) -> Bool {
        guard status.state == "idle" else { return false }
        guard status.needFiles == 0 else { return false }
        guard status.errorMessage == nil else { return false }
        guard hasConnectedPeer else { return false }
        guard let changedAt = stateChangedAt else { return false }
        if let existingDate, changedAt <= existingDate {
            return false
        }
        return true
    }

    /// Folders with at least one connected remote peer — the exchange evidence
    /// the sync-history detectors require (#94). Takes device IDs, not
    /// DeviceInfo (whose custom Decodable init suppresses the memberwise init
    /// tests would need). `FolderInfo.deviceIDs` already excludes this device
    /// (bridge folders.go strips stMyID).
    nonisolated static func foldersWithConnectedPeer(
        folders: [FolderInfo],
        connectedDeviceIDs: Set<String>
    ) -> Set<String> {
        Set(
            folders
                .filter { folder in folder.deviceIDs.contains { connectedDeviceIDs.contains($0) } }
                .map(\.id)
        )
    }

    @discardableResult
    private func upsertLastSyncDate(folderID: String, date: Date) -> Bool {
        if let existing = lastSyncTimeByFolder[folderID], existing >= date {
            return false
        }
        lastSyncTimeByFolder[folderID] = date
        if let lastSyncTime {
            if date > lastSyncTime {
                self.lastSyncTime = date
            }
        } else {
            lastSyncTime = date
        }
        return true
    }

    private func persistSyncHistory() {
        syncHistoryStore.save(
            globalLastSync: lastSyncTime,
            lastSyncByFolder: lastSyncTimeByFolder
        )
    }

    private func performForegroundSyncRequest(folderID: String?) async {
        if !isRunning {
            await start()
        }

        let normalizedFolderID = folderID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let availableFolders = await waitForFoldersForSyncRequest(maxWait: 3)

        // The engine refuses to scan a paused vault ("folder is paused"),
        // and that refusal became an app-wide "unexpected error" whenever
        // no other vault was asked (#473). The app has no control to pause
        // a vault: one is paused by the launch shield for vaults that
        // overlap (safety rule 1), or was by an earlier version, and its row
        // says so. Asking it to rescan cannot help, so a sync request leaves
        // paused vaults alone.
        let targetFolderIDs: [String]
        if let normalizedFolderID, !normalizedFolderID.isEmpty {
            guard let folder = availableFolders.first(where: { $0.id == normalizedFolderID }) else {
                logger.warning("Ignoring sync request for an unknown folder")
                return
            }
            guard !folder.paused else {
                logger.info("Ignoring sync request for a paused folder")
                return
            }
            targetFolderIDs = [normalizedFolderID]
        } else {
            guard !availableFolders.isEmpty else {
                logger.info("Ignoring sync request because no folders are configured")
                return
            }
            let unpaused = availableFolders.filter { !$0.paused }
            guard !unpaused.isEmpty else {
                logger.info("Ignoring sync request because every folder is paused")
                return
            }
            targetFolderIDs = unpaused.map(\.id)
        }

        guard !isAnySyncing else {
            logger.info("Ignoring sync request because a sync started while preparing the request")
            return
        }

        beginWidgetSyncSessionIfNeeded(startDate: Date())

        // Rescans block on the bridge lock — off the main actor (#184).
        let requestedIDs = Array(Set(targetFolderIDs)).sorted()
        let trigger = await Task.detached(priority: .userInitiated) { () -> (didTriggerSync: Bool, refusals: [ForegroundSyncRefusal]) in
            var didTriggerSync = false
            var refusals: [ForegroundSyncRefusal] = []
            for id in requestedIDs {
                if let err = SyncBridgeService.rescanFolder(folderID: id) {
                    refusals.append(ForegroundSyncRefusal(folderID: id, message: err, folderErrorReason: nil))
                    logger.error("Foreground sync trigger failed")
                } else {
                    didTriggerSync = true
                }
            }
            // Only a request that every rescan failed raises anything, so
            // only then is each refused vault's own state read.
            if !didTriggerSync {
                for index in refusals.indices {
                    refusals[index].folderErrorReason = await SyncthingManager.folderErrorReason(
                        afterRefusalOf: refusals[index].folderID
                    )
                }
            }
            return (didTriggerSync, refusals)
        }.value

        if trigger.didTriggerSync {
            error = nil
            userError = nil
            writeWidgetSnapshotIfNeeded(statusOverride: .syncing)
            return
        }

        if let raised = Self.foregroundSyncError(refusals: trigger.refusals) {
            error = raised
            userError = SyncUserError.from(
                rawMessage: raised,
                fallbackTitle: L10n.tr("Could Not Start Sync")
            )
        } else if !trigger.refusals.isEmpty {
            // The request reached the engine, and every vault it asked
            // answered for itself: its own card says what is wrong with its
            // folder and the way on. Nothing app-wide is wrong, and an error
            // an earlier request raised is out of date (#374).
            error = nil
            userError = nil
        }
        completeWidgetSyncSession(status: .error, completedAt: Date())
    }

    /// One rescan the engine refused during a foreground sync, with the
    /// reason the folder's own status gave for it right after.
    struct ForegroundSyncRefusal: Equatable, Sendable {
        let folderID: String
        let message: String
        var folderErrorReason: String?
    }

    /// What a foreground sync whose every rescan was refused raises as the
    /// app's error, nil when nothing (#374). A rescan the engine refused
    /// for a vault whose status gives a reason of
    /// `reasonsLeftToTheVaultsCard` is that vault's state, and the vault's
    /// own card says it with the way on. Raised app-wide, the engine's "folder
    /// path missing" read as "Configuration Error" beside that card, and it
    /// stayed after the vault was reconnected and synced again. Any other
    /// refusal is raised as before, the last one asked.
    nonisolated static func foregroundSyncError(refusals: [ForegroundSyncRefusal]) -> String? {
        refusals.last { refusal in
            guard let reason = refusal.folderErrorReason else { return true }
            return !reasonsLeftToTheVaultsCard.contains(reason)
        }?.message
    }

    /// The folder errors whose vault has a card of its own under Sync Issues
    /// that says what happened and the way on, so a foreground sync leaves a
    /// refused rescan of that vault to the card (#374): the dead-path errors
    /// of `pathErrorReasons`, and the engine's two refusals of a folder's
    /// directory (#329, decision 084) — a directory that is not the one the
    /// folder synced in, and a check that could not be made. Both go on by
    /// themselves once the folder is right, so an error raised app-wide for
    /// them would outlive its cause. A new reason goes into this set when its
    /// vault's own card speaks for it; into `pathErrorReasons` only when the
    /// vault's directory cannot be reached, because that set also gives the
    /// "storage no longer exists" card with Reconnect, the #315 and #330
    /// overrides and the widget's floor.
    nonisolated static let reasonsLeftToTheVaultsCard: Set<String> = pathErrorReasons.union([
        "folder_not_its_directory",
        "folder_directory_unchecked",
    ])

    /// The reason a folder's status gives right after the engine refused to
    /// rescan it; nil without one. The engine answers the request before it
    /// records the refusal as the folder's error, so a status without an
    /// error is read again, `attempts` times `pause` apart — about a quarter
    /// of a second in the app. One that never shows an error, or no status at
    /// all (no engine), gives nil, and the refusal is raised app-wide as
    /// before #374. The reads are injectable so the loop is tested.
    nonisolated static func folderErrorReason(
        afterRefusalOf folderID: String,
        attempts: Int = 25,
        pause: Duration = .milliseconds(10),
        readStatus: (String) -> SyncBridgeService.FolderStatusPayload? = {
            SyncBridgeService.getFolderStatus(folderID: $0)
        }
    ) async -> String? {
        for attempt in 0..<attempts {
            guard let status = readStatus(folderID) else { return nil }
            if status.state == "error" {
                return status.errorReason
            }
            if attempt < attempts - 1 {
                try? await Task.sleep(for: pause)
            }
        }
        return nil
    }

    /// The vaults a sync request asks the engine to rescan; none while no
    /// engine runs. The vaults shown stay through a read a stopped engine
    /// answered (#477), but a request has nothing to ask of a stopped
    /// engine: it ends before any rescan, error or widget write, as it did
    /// when that answer emptied the list.
    private func waitForFoldersForSyncRequest(maxWait: TimeInterval) async -> [FolderInfo] {
        let deadline = Date(timeIntervalSinceNow: maxWait)

        while Date() < deadline {
            refreshFolders()
            guard SyncBridgeService.isRunning() else { return [] }
            if !folders.isEmpty {
                return folders
            }
            try? await Task.sleep(for: .milliseconds(250))
        }

        refreshFolders()
        return SyncBridgeService.isRunning() ? folders : []
    }

    private func updateWidgetSyncMetrics(
        previousStatuses: [String: FolderStatusInfo],
        newStatuses: [String: FolderStatusInfo]
    ) {
        let wasSyncing = previousStatuses.values.contains { $0.state == "syncing" || $0.state == "scanning" }
        let isSyncingNow = newStatuses.values.contains { $0.state == "syncing" || $0.state == "scanning" }

        if isSyncingNow {
            beginWidgetSyncSessionIfNeeded(startDate: Date())
        } else if wasSyncing || activeWidgetSyncStart != nil {
            // Close the session BEFORE deriving the tier: with the session
            // still open, the cascade reports .syncing and the completion
            // write persists a stale snapshot the poll-end write immediately
            // replaces — two writes and widget reloads per completion (#77).
            finalizeWidgetSyncSession(completedAt: Date())
            writeWidgetSnapshotIfNeeded(
                statusOverride: currentWidgetSnapshotStatus(using: newStatuses)
            )
        }
    }

    private func beginWidgetSyncSessionIfNeeded(startDate: Date) {
        guard activeWidgetSyncStart == nil else { return }
        activeWidgetSyncStart = startDate
        activeWidgetSyncFilesSynced = 0
    }

    /// Roll the just-ended session into the last-sync metrics and clear it.
    /// Must run before the completion tier is derived (#77).
    private func finalizeWidgetSyncSession(completedAt: Date) {
        let startedAt = activeWidgetSyncStart ?? completedAt
        lastWidgetSyncCompletionTime = completedAt
        lastWidgetSyncDuration = max(0, completedAt.timeIntervalSince(startedAt))
        lastWidgetSyncFilesSynced = activeWidgetSyncFilesSynced
        activeWidgetSyncStart = nil
        activeWidgetSyncFilesSynced = 0
    }

    private func completeWidgetSyncSession(
        status: SyncStatus,
        completedAt: Date
    ) {
        finalizeWidgetSyncSession(completedAt: completedAt)
        writeWidgetSnapshotIfNeeded(statusOverride: status)
    }

    /// Status tier persisted for the widget. Derives from the SAME issue list
    /// the dashboard header and the "Sync Issues" section render (#73,
    /// decision 012) — before this, the widget only knew idle/syncing/error
    /// and kept a green check while a share was parked or a required peer was
    /// offline. Freshly polled statuses arrive via `using:` because this runs
    /// before `folderStatuses` is published, so a folder error in them is not
    /// yet visible to `unresolvedIssues`.
    private func currentWidgetSnapshotStatus(
        using statuses: [String: FolderStatusInfo]? = nil
    ) -> SyncStatus {
        let statuses = statuses ?? folderStatuses

        var severities = unresolvedIssues.map(\.severity)
        if statuses.values.contains(where: { $0.state == "error" }) {
            severities.append(.critical)
        }

        return SyncHeaderModel.deriveWidgetStatus(
            hasEngineError: error != nil || userError != nil,
            engineRunning: isRunning,
            issueSeverities: severities,
            hasUnreachableFolders: !unreachableFolders.isEmpty,
            isSyncing: activeWidgetSyncStart != nil ||
                statuses.values.contains(where: { $0.state == "syncing" || $0.state == "scanning" }),
            hasSyncFolders: !folders.isEmpty
        )
    }

    /// Max severity among issues that persist across a background sync — the
    /// floor `BackgroundSyncService.completeSync` folds into its widget write
    /// (#76). Excluded kinds are the ones a background run itself
    /// invalidates: `.staleSync` (a successful sync resolves staleness by
    /// definition) and `.backgroundSync` (the completion write knows the
    /// fresh outcome, which supersedes the persisted one) — including either
    /// would stick a false amber on the widget that only a foreground open
    /// could clear. Unreachable folders count as critical, mirroring the
    /// header cascade.
    nonisolated static func durableIssueFloor(
        issues: [(kind: SyncIssueItem.Kind, severity: SyncIssueSeverity)],
        hasUnreachableFolders: Bool
    ) -> WidgetSnapshotStore.IssueFloor {
        if hasUnreachableFolders { return .critical }
        var floor = WidgetSnapshotStore.IssueFloor.none
        for issue in issues where issue.kind != .staleSync && issue.kind != .backgroundSync {
            switch issue.severity {
            case .critical: return .critical
            case .warning: floor = .warning
            }
        }
        return floor
    }

    private func writeWidgetSnapshotIfNeeded(statusOverride: SyncStatus? = nil) {
        // Keep the persisted issue floor current on every write attempt, even
        // a deduped one — the floor can change (e.g. stale-sync warning joins
        // an existing attention state) without the snapshot changing.
        let issueFloor = Self.durableIssueFloor(
            issues: unresolvedIssues.map { ($0.kind, $0.severity) },
            hasUnreachableFolders: !unreachableFolders.isEmpty
        )
        if issueFloor != lastWrittenIssueFloor {
            lastWrittenIssueFloor = issueFloor
            WidgetSnapshotStore.writeIssueFloor(issueFloor)
        }

        let snapshot = WidgetSnapshotStore.Snapshot(
            lastSyncTime: WidgetSnapshotStore.iso8601String(from: lastWidgetSyncCompletionTime ?? lastSyncTime),
            lastSyncDuration: activeWidgetSyncStart == nil ? lastWidgetSyncDuration : 0,
            status: (statusOverride ?? currentWidgetSnapshotStatus()).wireValue,
            filesSynced: activeWidgetSyncStart == nil ? lastWidgetSyncFilesSynced : activeWidgetSyncFilesSynced,
            folderCount: folders.count
        )

        guard snapshot != lastWrittenWidgetSnapshot else { return }
        lastWrittenWidgetSnapshot = snapshot
        WidgetSnapshotStore.write(snapshot: snapshot)
    }

    func folderUserError(folderID: String) -> SyncUserError? {
        guard let status = folderStatuses[folderID], status.state == "error" else { return nil }
        // A vault with a copy found in its place gets the words of its card
        // wherever its error is shown (#315) — while that error is that its
        // directory cannot be reached. Any other error keeps its own text.
        if foldersWithoutTheirStorage.contains(folderID),
           let reason = status.errorReason, Self.pathErrorReasons.contains(reason) {
            let wholeFolder = FolderPathReconciler.loadRel()[folderID] == ""
            return .folderIsACopy(
                explanation: UnreachableFolder.copyExplanation(syncsSelectedFolderItself: wholeFolder)
            )
        }
        // The same for a vault whose own folder overlaps another vault's
        // (#330).
        if foldersOverlappingAnotherFolder.contains(folderID),
           let reason = status.errorReason, Self.pathErrorReasons.contains(reason) {
            return .folderOverlapsAnotherFolder(explanation: UnreachableFolder.overlapExplanation)
        }
        return SyncUserError.fromFolderStatus(
            reason: status.errorReason,
            message: status.errorMessage
        )
    }

    /// The vaults the "Vaults Have Sync Errors" card lists: every vault in
    /// error but those on a dead path, whose own recovery card speaks for
    /// them. Its rescan offer and its link are decided over the same vaults,
    /// so a vault the card does not list cannot bring them back (#329).
    var folderIDsOnTheErrorsCard: [String] {
        let unreachableIDs = Set(unreachableFolders.map(\.id))
        return folderIDsWithErrors.filter { !unreachableIDs.contains($0) }
    }

    /// True when at least one vault on the errors card could plausibly be
    /// helped by a rescan. A folder whose sync marker is gone cannot —
    /// Syncthing refuses to scan without the marker, by design — so when
    /// marker loss is the only error, the rescan CTA is hidden and the
    /// doctrine-002 prose is the guidance (#65). Nor can a vault with a copy
    /// in its place (#315) or another folder in its place (#329): a rescan
    /// asks the engine the same question and is refused again.
    var hasRescanableFolderErrors: Bool {
        folderIDsOnTheErrorsCard.contains { id in
            let category = folderUserError(folderID: id)?.category
            return category != .folderMarkerMissing
                && category != .folderIsACopy
                && category != .folderNotItsDirectory
        }
    }

    /// Where the errors card's "Learn how to fix" goes; nil for no link.
    /// The section on reconnecting and rescanning is right only while no
    /// vault on the card has a section of its own whose advice differs: for
    /// a copy or another folder in a vault's place a reconnect or a rescan
    /// is refused again, and a vault whose folder could not be checked is to
    /// be left as it is (#329). When every vault on the card is such an
    /// unchecked one, the card links to that section; otherwise each vault's
    /// own card links to its section.
    var folderErrorsTroubleshootingURL: URL? {
        let categories = folderIDsOnTheErrorsCard.map { folderUserError(folderID: $0)?.category }
        if !categories.isEmpty, categories.allSatisfy({ $0 == .folderUnchecked }) {
            return SyncUserError.troubleshootingURL(anchor: SyncUserError.folderUncheckedAnchor)
        }
        let ownSections: Set<SyncUserErrorCategory> = [.folderIsACopy, .folderNotItsDirectory, .folderUnchecked]
        guard !categories.contains(where: { $0.map(ownSections.contains) ?? false }),
              hasRescanableFolderErrors else { return nil }
        return SyncUserError.troubleshootingURL(anchor: "bookmark-access-expired")
    }

    /// A folder stuck in a path-related error that the launch-time path
    /// reconcile could not auto-heal — typically a legacy folder pointing at a
    /// since-removed app-container location (issue #25). Surfaced to the user as
    /// a guided "remove this vault" (or "reconnect") prompt instead of an inert
    /// permanent error.
    struct UnreachableFolder: Identifiable, Sendable {
        let id: String
        let label: String
        let path: String
        let reason: String
        /// True if the folder has a recorded Obsidian-relative mapping, meaning
        /// re-picking the Obsidian directory can rebase it (vs. a legacy folder
        /// that only ever lived in app storage and should just be removed).
        let hasObsidianMapping: Bool
        /// True if a directory of the folder's name exists under the selected
        /// folder and was refused: it is a copy, not the directory the folder
        /// synced in (#315). The card names that instead of missing storage.
        let foundDirectoryIsNotItsStorage: Bool
        /// True if the vault syncs the selected folder itself, as installs
        /// from before 3.0 can: what was refused is then the selected folder,
        /// not a folder in it.
        let syncsSelectedFolderItself: Bool
        /// True if the vault's own folder was found under the selected
        /// folder and refused because another vault syncs it, a folder
        /// inside it or one around it (#330).
        var foundDirectoryOverlapsAnotherFolder = false
        /// The other vaults set up in the selected folder (#310).
        var selectedFolderVaults: SelectedFolderVaults = .unknown

        /// Whether the card offers to select the Obsidian folder again. Not
        /// for an overlap: the vault's own folder was found, so no other
        /// selection holds it, and a reconnect only repeats the refusal. The
        /// card's way on is the one its text names (#330). Not while another
        /// vault is set up in the selected folder, or while that cannot be
        /// told yet: another selection would cut it off (#310, decision 060).
        var offersReconnect: Bool {
            hasObsidianMapping && !foundDirectoryOverlapsAnotherFolder
                && selectedFolderVaults.allowAnotherFolder
        }

        /// Whether the card says that other vaults keep it from offering
        /// another folder: only when it knows that they do. While that
        /// cannot be told yet, the card says what it says without them.
        private var otherVaultsSetUpThere: Bool {
            if case .known(let ids) = selectedFolderVaults { return !ids.isEmpty }
            return false
        }

        /// What the vault's card says is wrong. A directory that was found
        /// and refused gets its own text: "storage no longer exists" would
        /// send the user looking for a folder they can see. A card that does
        /// not offer another folder names no step that selects one (#310).
        var explanation: String {
            if foundDirectoryIsNotItsStorage {
                if offersReconnect {
                    return Self.copyExplanation(syncsSelectedFolderItself: syncsSelectedFolderItself)
                }
                return Self.copyExplanationWithoutAnotherFolder(
                    syncsSelectedFolderItself: syncsSelectedFolderItself,
                    otherVaultsSetUpThere: otherVaultsSetUpThere
                )
            }
            if foundDirectoryOverlapsAnotherFolder {
                return Self.overlapExplanation
            }
            if otherVaultsSetUpThere, hasObsidianMapping {
                return Self.goneExplanationWhileOtherVaultsAreSetUp
            }
            return L10n.tr("This vault points to storage that no longer exists on this iPhone, so it can no longer sync.")
        }

        /// A vault whose folder is gone while other vaults are still set up
        /// in the selected folder (#310) — syncing, or stopped in their
        /// place: no other folder can be selected now, so the ways on are
        /// moving the folder back and accepting the vault again.
        static var goneExplanationWhileOtherVaultsAreSetUp: String {
            L10n.tr("This vault points to storage that no longer exists on this iPhone, so it can no longer sync. Other vaults are still set up in the folder you selected, so VaultSync does not offer another folder now: selecting one would cut them off from their folders. If you moved this vault's folder, move it back to its place, shown under Location on the vault's page. Otherwise remove this vault and accept the vault again under Pending Shares once it shows there.")
        }

        /// A copy found while the card offers no other folder (#310): the
        /// copy's text without a step that selects one — because other vaults
        /// are set up in the selected folder, or because that cannot be told
        /// yet, which it then says. Where the vault syncs in a folder of the
        /// selected folder's, accepting it again is a way on that needs no
        /// selection. Where it syncs the selected folder itself, it is not:
        /// the selected folder then holds a vault, and a share is never
        /// accepted into such a folder (decision 058) — the card says when
        /// VaultSync offers the way on instead.
        static func copyExplanationWithoutAnotherFolder(
            syncsSelectedFolderItself: Bool,
            otherVaultsSetUpThere: Bool
        ) -> String {
            switch (syncsSelectedFolderItself, otherVaultsSetUpThere) {
            case (false, true):
                return L10n.tr("A folder with this vault's name is in the folder you selected, but it is a copy, not the folder this vault synced in. VaultSync does not continue in a copy. Other vaults are still set up in the folder you selected, so VaultSync does not offer another folder now: selecting one would cut them off from their folders. Remove this vault and accept the vault again under Pending Shares once it shows there. If the share then says that its folder already holds files, do not combine them: tap \"Choose Vault…\" and give the vault another folder name.")
            case (false, false):
                return L10n.tr("A folder with this vault's name is in the folder you selected, but it is a copy, not the folder this vault synced in. VaultSync does not continue in a copy. VaultSync cannot tell yet whether other vaults are set up in the folder you selected, so it offers no other folder for now. If the vault's own folder is gone, remove this vault and accept the vault again under Pending Shares once it shows there. If the share then says that its folder already holds files, do not combine them: tap \"Choose Vault…\" and give the vault another folder name.")
            case (true, true):
                return L10n.tr("The folder you selected is a copy, not the folder this vault synced in. VaultSync does not continue in a copy. Other vaults are still set up in the folder you selected, so VaultSync does not offer another folder now: selecting one would cut them off from their folders. Once no other vault is set up there, VaultSync offers another folder.")
            case (true, false):
                return L10n.tr("The folder you selected is a copy, not the folder this vault synced in. VaultSync does not continue in a copy. VaultSync cannot tell yet whether other vaults are set up in the folder you selected, so it offers no other folder for now.")
            }
        }

        /// Where the rest is said — what selecting another folder does to
        /// the other vaults, and what to do with the copy afterwards. Only
        /// the cards for a copy and for an overlap have a section of their
        /// own.
        var troubleshootingURL: URL? {
            if foundDirectoryIsNotItsStorage {
                return SyncUserError.troubleshootingURL(anchor: SyncUserError.folderIsACopyAnchor)
            }
            if foundDirectoryOverlapsAnotherFolder {
                return SyncUserError.troubleshootingURL(anchor: SyncUserError.folderOverlapsAnotherFolderAnchor)
            }
            return nil
        }

        /// What was found and the way on, for a vault whose own folder
        /// overlaps another vault's — where that one is, or where it would
        /// have been repaired to with this one (#330, decision 082). Removing
        /// either vault lets the other go on at the next reconcile; removing
        /// this one changes nothing on disk, and accepted again it arrives
        /// in a folder of its own — never combined with what a folder holds.
        static var overlapExplanation: String {
            L10n.tr("This vault's folder was found, but it is another vault's folder too, or lies inside or around another vault's folder. Two vaults never sync in one place, so VaultSync does not continue this vault there; when one of the two is removed, the other goes on there. To bring this vault back, remove it and accept the vault again under Pending Shares once it shows there — it gets a folder of its own. If the share then says that its folder already holds files, do not combine them: tap \"Choose Vault…\" and give the vault another folder name.")
        }

        /// What was found and the way on. Never to combine the share with
        /// the copy: a copy can hold older text of a note, and combining
        /// would send that out as the newer version (#331). The step hangs
        /// on what the share says about its folder, and `removeFolder` sees
        /// to it that the share says so: a folder name remembered for it
        /// stops standing for consent (decisions 002, 007).
        static func copyExplanation(syncsSelectedFolderItself: Bool) -> String {
            if syncsSelectedFolderItself {
                // No folder of the vault's name is involved, and selecting
                // "the folder that contains it" would offer the bridge a
                // folder without the marker.
                return L10n.tr("The folder you selected is a copy, not the folder this vault synced in. VaultSync does not continue in a copy. If the vault's own folder still exists, select that folder itself. Otherwise remove this vault and select the folder that contains your vaults; then accept the vault again under Pending Shares once it shows there.")
            }
            return L10n.tr("A folder with this vault's name is in the folder you selected, but it is a copy, not the folder this vault synced in. VaultSync does not continue in a copy. If the vault's own folder still exists, select the folder that contains it. Otherwise remove this vault and accept the vault again under Pending Shares once it shows there. If the share then says that its folder already holds files, do not combine them: tap \"Choose Vault…\" and give the vault another folder name.")
        }
    }

    /// The folder errors that say a folder's directory cannot be reached:
    /// the set of the "storage no longer exists" card (`unreachableFolders`,
    /// with Reconnect and Remove), of the #315 and #330 overrides and of the
    /// widget's floor. A reason whose vault's directory is there does not
    /// belong here; what a foreground sync leaves to a vault's own card is
    /// `reasonsLeftToTheVaultsCard` (#374).
    private nonisolated static let pathErrorReasons: Set<String> = [
        "folder_path_missing",
        "permission_denied",
        "folder_path_invalid",
        "folder_path_unreadable",
    ]

    /// Where, under the selected folder, the copies lie that were refused in
    /// a vault's place — relative paths, "" for the selected folder itself.
    /// They are no vaults waiting to be shared (#315). Nor is a vault's own
    /// folder that was refused because it overlaps another vault's (#330):
    /// its card speaks for it.
    var refusedCopyRels: [String] {
        refusedCopyRels(rel: FolderPathReconciler.loadRel())
    }

    func refusedCopyRels(rel: [String: String]) -> [String] {
        foldersWithoutTheirStorage.union(foldersOverlappingAnotherFolder).compactMap { rel[$0] }
    }

    /// A copy found in a vault's place is a finding about folders the user
    /// can change in the Files app while VaultSync is in the background: the
    /// copy deleted, the vault's own folder put where the copy was. A return
    /// to the app over a running engine reconciles nothing by itself, so the
    /// card would go on describing what is no longer there. Reconciles again
    /// while a finding is shown — a copy, or an overlap with another vault's
    /// folder (#330); nil when there is none.
    @discardableResult
    func recheckCopiesFound(obsidianRoot: String?) -> Task<Void, Never>? {
        guard !foldersWithoutTheirStorage.isEmpty || !foldersOverlappingAnotherFolder.isEmpty else { return nil }
        return reconcileFolderPaths(obsidianRoot: obsidianRoot)
    }

    var unreachableFolders: [UnreachableFolder] {
        unreachableFolders(rel: FolderPathReconciler.loadRel())
    }

    /// The vaults' cards with the selected folder as the folder picker will
    /// see it: once access to it is lost (`selectedFolderReadable` false),
    /// the picker asks with no selected folder and cuts nothing off, so no
    /// card says that other vaults keep it from offering one (#310).
    func unreachableFolders(selectedFolderReadable: Bool) -> [UnreachableFolder] {
        unreachableFolders(rel: FolderPathReconciler.loadRel(), selectedFolderReadable: selectedFolderReadable)
    }

    /// The vaults whose folder cannot be reached, by the place each was
    /// recorded at under the selected folder (`rel`). The rule is asked once
    /// for all cards; each card leaves its own vault out of it.
    func unreachableFolders(rel: [String: String], selectedFolderReadable: Bool = true) -> [UnreachableFolder] {
        var others: SelectedFolderVaults?
        return folders.compactMap { folder in
            guard let status = folderStatuses[folder.id], status.state == "error",
                  let reason = status.errorReason, Self.pathErrorReasons.contains(reason)
            else { return nil }
            if others == nil {
                others = vaultsSyncingInSelectedFolder(
                    selectedRoot: selectedFolderReadable ? lastReconcileObsidianRoot : nil
                )
            }
            return UnreachableFolder(
                id: folder.id,
                label: folder.label.isEmpty ? folder.id : folder.label,
                path: status.errorPath ?? folder.path,
                reason: reason,
                hasObsidianMapping: rel[folder.id] != nil,
                foundDirectoryIsNotItsStorage: foldersWithoutTheirStorage.contains(folder.id),
                syncsSelectedFolderItself: rel[folder.id] == "",
                foundDirectoryOverlapsAnotherFolder: foldersOverlappingAnotherFolder.contains(folder.id),
                selectedFolderVaults: (others ?? .unknown).excluding(folder.id)
            )
        }
    }

    func ignorePendingFolder(id: String) {
        ignoredPendingFolderIDs.insert(id)
        persistIgnoredPendingFolderIDs()
        // Nor is setting a share aside undone by its waiting accept landing
        // later (#341). Its row offers no "Ignore for Now" while it waits;
        // this holds for any other caller.
        acceptsAwaitingConfirmation.removeValue(forKey: id)
    }

    func unignorePendingFolder(id: String) {
        ignoredPendingFolderIDs.remove(id)
        persistIgnoredPendingFolderIDs()
    }

    private static func configDirectory() -> String {
        let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let syncDir = documentsURL.appendingPathComponent("syncthing", isDirectory: true)
        return syncDir.path
    }

    private func markPendingShareSeen() {
        guard !hasSeenPendingFolderOffer else { return }
        hasSeenPendingFolderOffer = true
        userRemovedRecordDefaults.set(true, forKey: Self.hasSeenPendingOfferDefaultsKey)
    }

    private func pruneIgnoredPendingFolders(availableFolderIDs: Set<String>) {
        let filtered = ignoredPendingFolderIDs.intersection(availableFolderIDs)
        guard filtered != ignoredPendingFolderIDs else { return }
        ignoredPendingFolderIDs = filtered
        persistIgnoredPendingFolderIDs()
    }

    private func persistIgnoredPendingFolderIDs() {
        UserDefaults.standard.set(Array(ignoredPendingFolderIDs).sorted(), forKey: Self.ignoredPendingFoldersDefaultsKey)
    }

    private func persistUserRemovedFolderIDs() {
        userRemovedRecordDefaults.set(Array(userRemovedFolderIDs).sorted(), forKey: Self.userRemovedFoldersDefaultsKey)
    }

    private static func loadUserRemovedFolderIDs(from defaults: UserDefaults = .standard) -> Set<String> {
        guard let values = defaults.array(forKey: userRemovedFoldersDefaultsKey) as? [String] else {
            return []
        }
        return Set(values)
    }

    private static func loadIgnoredPendingFolderIDs() -> Set<String> {
        guard let values = UserDefaults.standard.array(forKey: ignoredPendingFoldersDefaultsKey) as? [String] else {
            return []
        }
        return Set(values)
    }

    // MARK: - Sync Filters (Ignore Patterns)

    private static let recommendationSheetShownKey = "syncthing.recommendationSheetShownFolders"

    /// Read current `.stignore` lines, distinguishing "no patterns yet" from
    /// "could not read or parse". Returns nil when the bridge reports a failed
    /// read — an `{"error": …}` object instead of a list (#182) — or when its
    /// output cannot be decoded. Used internally by every read-modify-write
    /// flow so a failed read can never silently cause `.stignore` to be
    /// overwritten with an empty list (data-loss guard).
    private func readIgnorePatternsOrNil(folderID: String) -> [String]? {
        Self.readIgnorePatternsFromBridge(folderID: folderID)
    }

    /// Serializes every `.stignore` read-modify-write this app performs
    /// (#184). The skip flow runs its RMW off the main actor while the
    /// preset toggles run on it; without one boundary the two can read the
    /// same old list and the last write drops the other's rule. Held across
    /// the read and the write, and across the skip's write of its lines; never
    /// across the skip's removal, which waits for a scan (#617), or a rescan.
    private nonisolated static let ignoreRulesLock = OSAllocatedUnfairLock()

    /// Read, transform and write a folder's `.stignore` under the ignore
    /// rules lock. `transform` returns nil to skip the write (nothing to
    /// change); a failed read never writes.
    private nonisolated static func modifyIgnorePatterns(
        folderID: String,
        _ transform: ([String]) -> [String]?
    ) -> SyncUserError? {
        ignoreRulesLock.withLockUnchecked {
            guard let current = readIgnorePatternsFromBridge(folderID: folderID) else {
                return unreadableFiltersUserError()
            }
            guard let next = transform(current) else { return nil }
            return writeIgnorePatternsToBridge(folderID: folderID, patterns: next)
        }
    }

    /// The bridge read behind `readIgnorePatternsOrNil`, callable off the
    /// main actor (#184).
    private nonisolated static func readIgnorePatternsFromBridge(folderID: String) -> [String]? {
        let raw = SyncBridgeService.getFolderIgnores(folderID: folderID)
        guard let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            return nil
        }
        return decoded
    }

    private func unreadableFiltersError() -> SyncUserError {
        Self.unreadableFiltersUserError()
    }

    private nonisolated static func unreadableFiltersUserError() -> SyncUserError {
        SyncUserError.from(rawMessage: L10n.tr("Could not read current sync filters. Please try again."))
    }

    /// Read current `.stignore` lines for a folder. Returns nil when the
    /// filter file could not be read (#182): the view then shows "unavailable"
    /// instead of an empty list that would claim there are no filters.
    /// Read-modify-write flows must use `readIgnorePatternsOrNil` instead.
    func ignorePatterns(folderID: String) -> [String]? {
        readIgnorePatternsOrNil(folderID: folderID)
    }

    /// Replace all `.stignore` lines for a folder.
    @discardableResult
    func setIgnorePatterns(folderID: String, patterns: [String]) -> SyncUserError? {
        Self.writeIgnorePatternsToBridge(folderID: folderID, patterns: patterns)
    }

    /// The bridge write behind `setIgnorePatterns`, callable off the main
    /// actor (#184).
    private nonisolated static func writeIgnorePatternsToBridge(folderID: String, patterns: [String]) -> SyncUserError? {
        guard let data = try? JSONEncoder().encode(patterns),
              let json = String(data: data, encoding: .utf8) else {
            return SyncUserError.from(rawMessage: "encoding ignore patterns failed")
        }
        if let err = SyncBridgeService.setFolderIgnores(folderID: folderID, ignoresJSON: json) {
            return SyncUserError.from(rawMessage: err)
        }
        return nil
    }

    /// Atomically add or remove a preset's patterns from `.stignore`. Aborts
    /// without writing if the current `.stignore` cannot be parsed, so an
    /// unreadable bridge response can never wipe existing rules.
    @discardableResult
    func togglePreset(_ preset: IgnorePreset, folderID: String, enabled: Bool) -> SyncUserError? {
        Self.modifyIgnorePatterns(folderID: folderID) { existing in
            var current = existing
            let presetSet = Set(preset.patterns)
            if enabled {
                for pattern in preset.patterns where !current.contains(pattern) {
                    current.append(pattern)
                }
            } else {
                current.removeAll { presetSet.contains($0) }
            }
            return current
        }
    }

    /// Add a single pattern (e.g. exact relPath from a conflict). No-op if
    /// already present. Aborts without writing if the current `.stignore`
    /// cannot be parsed.
    @discardableResult
    func addIgnorePattern(_ pattern: String, folderID: String) -> SyncUserError? {
        addIgnorePatterns([pattern], folderID: folderID)
    }

    /// Add multiple patterns at once, preserving the order of existing lines and
    /// appending only those not already present (intra-batch duplicates are also
    /// skipped). No-op if every pattern is already present. Aborts without
    /// writing if the current `.stignore` cannot be parsed, so an unreadable
    /// bridge response can never wipe or reorder existing rules.
    @discardableResult
    func addIgnorePatterns(_ patterns: [String], folderID: String) -> SyncUserError? {
        Self.modifyIgnorePatterns(folderID: folderID) { existing in
            var current = existing
            var seen = Set(current)
            var appended = false
            for pattern in patterns where !seen.contains(pattern) {
                current.append(pattern)
                seen.insert(pattern)
                appended = true
            }
            return appended ? current : nil
        }
    }

    /// Remove the given patterns from `.stignore`, preserving the order of every
    /// remaining line. No-op if none are present. Aborts without writing if the
    /// current `.stignore` cannot be parsed — so a delete never silently
    /// reorders the file (Syncthing matches first-pattern-wins, so order is
    /// semantically significant, e.g. for `!` un-ignore rules).
    @discardableResult
    func removeIgnorePatterns(_ patterns: [String], folderID: String) -> SyncUserError? {
        Self.modifyIgnorePatterns(folderID: folderID) { existing in
            var current = existing
            let removeSet = Set(patterns)
            let before = current.count
            current.removeAll { removeSet.contains($0) }
            return current.count != before ? current : nil
        }
    }

    /// Apply a target set of preset toggles and detected-pattern toggles to
    /// `.stignore`. Sheet-managed entries (preset patterns + the given
    /// detected items) are removed first, then re-added only if currently
    /// enabled, so deselecting actually takes effect. Custom patterns the
    /// user added previously are preserved. Aborts without writing if the
    /// current `.stignore` cannot be parsed.
    @discardableResult
    func applyRecommendedFilters(
        folderID: String,
        enabledPresetIDs: Set<String>,
        detectedPatterns: [String],
        enabledDetectedPatterns: Set<String>
    ) -> SyncUserError? {
        Self.modifyIgnorePatterns(folderID: folderID) { existing in
            let managed = Set(IgnorePreset.all.flatMap(\.patterns))
                .union(detectedPatterns)
            var patterns = existing.filter { !managed.contains($0) }

            for preset in IgnorePreset.all where enabledPresetIDs.contains(preset.id) {
                for pattern in preset.patterns where !patterns.contains(pattern) {
                    patterns.append(pattern)
                }
            }
            for pattern in enabledDetectedPatterns where !patterns.contains(pattern) {
                patterns.append(pattern)
            }
            return patterns
        }
    }

    /// Run the Go-side scanner for known heavy directories.
    /// `nonisolated static` so views can dispatch it on a detached Task without
    /// blocking the main actor.
    nonisolated static func scanFolderForKnownPatterns(folderID: String) -> [DetectedPattern] {
        let raw = SyncBridgeService.scanFolderForKnownPatterns(folderID: folderID)
        guard let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(DetectedScan.self, from: data) else {
            return []
        }
        return decoded.detected
    }

    func hasShownRecommendationSheet(folderID: String) -> Bool {
        let shown = UserDefaults.standard.array(forKey: Self.recommendationSheetShownKey) as? [String] ?? []
        return shown.contains(folderID)
    }

    func markRecommendationSheetShown(folderID: String) {
        var shown = UserDefaults.standard.array(forKey: Self.recommendationSheetShownKey) as? [String] ?? []
        guard !shown.contains(folderID) else { return }
        shown.append(folderID)
        UserDefaults.standard.set(shown, forKey: Self.recommendationSheetShownKey)
    }

    // MARK: - Skip Family

    /// The second line VaultSync 3.0.1 and older wrote for a skipped note,
    /// beside the note's path as is: Sync Filters still shows such a pair as
    /// one entry. The skip itself writes the lines the bridge builds (#617).
    /// Example: "Personal/diary.md" -> "Personal/diary.sync-conflict-*".
    /// Files with no extension: "Makefile" -> "Makefile.sync-conflict-*".
    nonisolated static func conflictGlob(forOriginalPath originalPath: String) -> String {
        // Defensive: empty / root-equivalent inputs cannot have meaningful conflict copies.
        // Return the input unchanged so callers (e.g. group()) treat it as a singleton.
        let trimmed = originalPath.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed == "." || trimmed == "/" {
            return originalPath
        }
        let url = URL(fileURLWithPath: originalPath)
        let ext = url.pathExtension
        let stem = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        let parent = url.deletingLastPathComponent().relativePath
        let glob = "\(stem).sync-conflict-*"
        if parent.isEmpty || parent == "." {
            return glob
        }
        return "\(parent)/\(glob)"
    }

    /// Perform the full "Always skip on this iPhone" action:
    ///   1. Under the ignore rules lock, add the two lines the bridge builds for
    ///      the note — the note and its conflict copies — to `.stignore`, once
    ///      the bridge has checked that they take the note, its copies and
    ///      nothing else (#617). A paused vault gets nothing written.
    ///   2. Without the lock, remove the copies those lines ignore: the bridge
    ///      first scans them through the vault's own queue and checks that the
    ///      lines are in force and unchanged; otherwise it removes nothing and
    ///      takes its lines out again (decision 108).
    ///   3. Refresh the iOS-side conflict cache so the resolved conflict disappears.
    /// Both steps need the note: for a note that is gone nothing is written or
    /// removed, and a note that goes after the write takes the lines out again
    /// (#604, decision 106).
    /// Returns:
    ///   - `error`: a user-facing error if a step failed; check
    ///     `removedConflicts` to see how many copies were actually deleted
    ///     before the failure.
    ///   - `removedConflicts`: the number of on-disk conflict-copy files that were deleted.
    ///   - `refusal`: the bridge refused for the note's state (#604) or for
    ///     the filter lines (#617).
    @discardableResult
    func skipFileAndCleanupConflicts(folderID: String, originalPath: String) async -> (error: SyncUserError?, removedConflicts: Int, refusal: SyncBridgeService.ConflictRefusal?) {
        // The filter write, the scan the removal waits for and the removal
        // block on disk and on the engine — off the main actor (#184). Only
        // the cache refresh touches manager state, and it runs after every
        // outcome so a partial cleanup is visible too.
        let folderIDs = folders.map(\.id)
        let (outcome, snapshot) = await Task.detached(priority: .userInitiated) {
            let outcome = Self.performSkipFileAndCleanup(folderID: folderID, originalPath: originalPath)
            // The conflict cache refresh walks every folder through the
            // bridge — the same detached work, not the main actor (#184).
            return (outcome, Self.conflictSnapshot(folderIDs: folderIDs))
        }.value
        applyConflictSnapshot(snapshot)
        return outcome
    }

    /// The bridge sequence behind `skipFileAndCleanupConflicts`: the filter
    /// write under the ignore rules lock, then the removal without it. No
    /// rescan follows: the engine schedules one for every filter write, and
    /// the removal scans the copies itself. Pure bridge work, no manager
    /// state (#184).
    private nonisolated static func performSkipFileAndCleanup(
        folderID: String,
        originalPath: String
    ) -> (error: SyncUserError?, removedConflicts: Int, refusal: SyncBridgeService.ConflictRefusal?) {
        let write = ignoreRulesLock.withLockUnchecked {
            SyncBridgeService.skipFileWriteFilters(folderID: folderID, originalPath: originalPath)
        }
        if let writeError = write.error {
            return skipResult(bridgeError: writeError, removed: 0)
        }

        let removal = SyncBridgeService.skipFileRemoveConflictCopies(
            folderID: folderID,
            originalPath: originalPath,
            added: write.added
        )
        if let removalError = removal.error {
            return skipResult(bridgeError: removalError, removed: removal.removed)
        }
        return (nil, removal.removed, nil)
    }

    /// The skip's report of a bridge error: a refusal for the note's state
    /// (#604) or for the filter lines (#617) keeps its kind; every error
    /// keeps the message it had before.
    nonisolated static func skipResult(
        bridgeError: String,
        removed: Int
    ) -> (error: SyncUserError?, removedConflicts: Int, refusal: SyncBridgeService.ConflictRefusal?) {
        // A failed read of the filters writes nothing (#182).
        if bridgeError.hasPrefix(SyncBridgeService.skipFiltersUnreadablePrefix) {
            return (unreadableFiltersUserError(), removed, nil)
        }
        return (SyncUserError.from(rawMessage: bridgeError), removed, SyncBridgeService.ConflictRefusal(bridgeAnswer: bridgeError))
    }

    // MARK: - Test hooks

    #if DEBUG
    /// The answer the notice judges by, for a design preview that shows it
    /// on paths that never settle (#310): settling them would release the
    /// automatic accept pass over the preview's pending share.
    @ObservationIgnored var _previewSelectedFolderVaults: SelectedFolderVaults?

    /// What `_testUseRemoval` put in the place of the bridge's removal and
    /// of the defaults the removal record is kept in. Compiled for tests
    /// only: a release build has neither.
    @ObservationIgnored private var _testRemoval: (bridge: (String) -> String?, defaults: UserDefaults)?

    /// Answers every removal with `bridge` instead of the engine and keeps
    /// the record of removed folders in `defaults`, read from there at once
    /// the way a manager reads it at launch (#343), and with it the note
    /// that a pending share was seen, which a removal's refresh writes
    /// there (#341). A test then needs neither the engine nor the standard
    /// defaults, which other suites write at the same time.
    func _testUseRemoval(bridge: @escaping (String) -> String?, defaults: UserDefaults) {
        _testRemoval = (bridge, defaults)
        userRemovedFolderIDs = Self.loadUserRemovedFolderIDs(from: defaults)
        hasSeenPendingFolderOffer = defaults.bool(forKey: Self.hasSeenPendingOfferDefaultsKey)
    }

    /// Answers the rescan a restored note asks for instead of the engine
    /// (#604). Compiled for tests only.
    nonisolated static let _testRescanAfterRestore = OSAllocatedUnfairLock<(@Sendable (String) -> String?)?>(initialState: nil)

    /// What `_testUseAccept` put in the place of the bridge's accept.
    /// Compiled for tests only.
    @ObservationIgnored private var _testAccept: ((String) -> String?)?

    /// Answers every accept with `bridge` instead of the engine (#341).
    func _testUseAccept(bridge: @escaping (String) -> String?) {
        _testAccept = bridge
    }

    /// What `_testUseAcceptInFlight` put in the place of the bridge's answer
    /// whether an accept is still queued. Compiled for tests only.
    @ObservationIgnored private var _testAcceptInFlight: ((String) -> Bool)?

    /// Answers whether an accept is still queued with `inFlight` instead of
    /// the engine (#341).
    func _testUseAcceptInFlight(_ inFlight: @escaping (String) -> Bool) {
        _testAcceptInFlight = inFlight
    }

    /// What `_testUseFolderRead` put in the place of the bridge's folder
    /// list. Compiled for tests only.
    @ObservationIgnored private var _testFolderRead: (() -> String)?

    /// Reads the folder list from `read` instead of the engine when the
    /// manager refreshes it itself, as around an accept (#341). The list is
    /// applied as one running engine's whole answer, also while no engine
    /// runs (#477).
    func _testUseFolderRead(_ read: @escaping () -> String) {
        _testFolderRead = read
    }

    /// What `_testUsePendingRead` put in the place of the bridge's list of
    /// pending shares. Compiled for tests only.
    @ObservationIgnored private var _testPendingRead: (() -> String)?

    /// Reads the offered shares from `read` instead of the engine when the
    /// manager refreshes them itself, after an accept (#464) or a removal
    /// (#341).
    func _testUsePendingRead(_ read: @escaping () -> String) {
        _testPendingRead = read
    }

    /// Runs in the poll right after it found the engine running and before
    /// it reads anything, on the poll's own thread: a test stops the engine
    /// there, as the end of a background run can (#464). Compiled for tests
    /// only.
    nonisolated static let _testAfterPollCheck = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    /// The poll's two reads that settle a waiting accept (#341): whether the
    /// engine still holds it, and the folder list.
    struct PollReads: Sendable {
        var acceptInFlight: @Sendable (String) -> Bool
        var foldersJSON: @Sendable () -> String
    }

    /// Takes the place of the poll's two reads that settle a waiting accept,
    /// on the poll's own thread (#341). Compiled for tests only.
    nonisolated static let _testPollReads = OSAllocatedUnfairLock<PollReads?>(initialState: nil)

    /// Runs one poll, as the timer does.
    func _testPollOnce() async {
        await pollBridgeState()
    }

    /// Runs in the poll's read of the vaults' states and conflicts, after
    /// its leading generation check and before the first read, on the
    /// poll's own thread: a test stops the engine there, or resets the
    /// manager meanwhile (#477). Compiled for tests only.
    nonisolated static let _testInPollStatusRead = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    /// Runs in a conflict read (`conflictSnapshot`) after its leading
    /// generation check and before the first read: a test stops the engine
    /// there (#477). Compiled for tests only.
    nonisolated static let _testInConflictRead = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    /// Applies `read` the way the poll does (#464); `attachment` stands for
    /// a read that began under an earlier attachment, `refreshesBeforeRead`
    /// for one that began before a `refreshPendingFolders` (#341).
    func _testApplyPolledPendingRead(_ read: PendingFolderRead, attachment: Int? = nil, refreshesBeforeRead: Int? = nil) {
        applyPolledPendingFolderRead(
            read,
            attachment: attachment ?? engineAttachment,
            refreshesBeforeRead: refreshesBeforeRead ?? pendingFolderRefreshes
        )
    }

    func _testPendingFolderRefreshes() -> Int {
        pendingFolderRefreshes
    }

    /// Reads the offered shares again, as a removal or an accept does.
    func _testRefreshPendingFolders() {
        refreshPendingFolders()
    }

    func _testEngineAttachment() -> Int {
        engineAttachment
    }

    func _testApplyDeviceList(_ newDevices: [DeviceInfo]) {
        applyDeviceList(newDevices)
    }

    func _testSetFolders(_ newFolders: [FolderInfo]) {
        folders = newFolders
    }

    func _testApplyPolledFolderRead(json: String, readStartedAt: TimeInterval, engineRunningAcrossRead: Bool) {
        if applyFolderRead(json: json, readStartedAt: readStartedAt, engineRunningAcrossRead: engineRunningAcrossRead) {
            refreshObsidianVisibilityIfInputsChanged()
        }
    }

    func _testSetPendingFolders(_ newPending: [PendingFolderInfo]) {
        pendingFolders = newPending
    }

    func _testSetObsidianVisibilityFindings(_ findings: [ObsidianVisibility.Finding]) {
        obsidianVisibilityFindings = findings
    }

    func _testSetEngineStartedAt(_ date: Date?) {
        engineStartedAt = date
    }

    func _testEngineDeathAutoRestartConsumed() -> Bool {
        engineDeathAutoRestartConsumed
    }

    func _testMarkEngineDeathAutoRestartConsumed() {
        engineDeathAutoRestartConsumed = true
    }

    func _testSetConflictFiles(_ newConflicts: [String: [ConflictInfo]]) {
        conflictFiles = newConflicts
    }

    func _testSetFolderStatuses(_ newStatuses: [String: FolderStatusInfo]) {
        folderStatuses = newStatuses
    }

    func _testRaise(error newError: String?, userError newUserError: SyncUserError?) {
        error = newError
        userError = newUserError
    }

    func _testSetFoldersWithoutTheirStorage(_ folderIDs: Set<String>) {
        foldersWithoutTheirStorage = folderIDs
    }

    func _testSetFoldersOverlappingAnotherFolder(_ folderIDs: Set<String>) {
        foldersOverlappingAnotherFolder = folderIDs
    }

    /// Begins a reconcile pass the way `reconcileFolderPaths` does, without
    /// its detached work: the test decides when it ends, and with what.
    func _testBeginReconcile() -> PathSettlement.Token {
        pathSettlement.reconcileBegan()
    }

    /// The selected folder as a path reconcile would have been given it.
    func _testSetLastReconcileObsidianRoot(_ root: String?) {
        lastReconcileObsidianRoot = root
    }

    func _testFinishReconcile(_ token: PathSettlement.Token, finding outcome: FolderPathReconciler.Outcome) {
        markReconcile(token: token, completed: true, outcome: outcome)
    }

    func _testSetRunning(_ running: Bool) {
        isRunning = running
    }

    /// Seeds the sync history the dashboard reads (header subtitle, the #94
    /// "waiting for first sync" floor) without touching the history store.
    func _testSetLastSyncTimes(global: Date?, byFolder: [String: Date]) {
        lastSyncTime = global
        lastSyncTimeByFolder = byFolder
    }

    func _testUpdateWidgetSyncMetrics(
        previousStatuses: [String: FolderStatusInfo],
        newStatuses: [String: FolderStatusInfo]
    ) {
        updateWidgetSyncMetrics(previousStatuses: previousStatuses, newStatuses: newStatuses)
    }

    func _testWriteWidgetSnapshot() {
        writeWidgetSnapshotIfNeeded()
    }

    func _testLastWrittenWidgetSnapshot() -> WidgetSnapshotStore.Snapshot? {
        lastWrittenWidgetSnapshot
    }

    func _testLastWrittenIssueFloor() -> WidgetSnapshotStore.IssueFloor? {
        lastWrittenIssueFloor
    }

    /// Init restores the last background outcome from `UserDefaults.standard`,
    /// which parallel suites share — tests that assert on the issue cascade
    /// clear it to stay hermetic.
    func _testSetLastBackgroundSyncOutcome(_ outcome: BackgroundSyncService.SyncOutcome?) {
        adoptBackgroundOutcome(outcome)
    }

    func _testBackgroundOutcomeSeenAt() -> TimeInterval {
        backgroundOutcomeSeenAt
    }
    #endif
}
