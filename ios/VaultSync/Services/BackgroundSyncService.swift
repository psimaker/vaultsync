import BackgroundTasks
import Foundation
import UIKit
import UserNotifications
import os

private let logger = Logger(subsystem: "eu.vaultsync.app", category: "background")

/// Wrapper to pass non-Sendable BGTask types across concurrency boundaries.
/// Safe because BGTask ownership is transferred from the system exclusively to our handler.
private struct UnsafeSendable<T>: @unchecked Sendable {
    let value: T
}

/// Closes the race between installing a BGTask expiration handler and starting
/// the Swift task it must cancel. A new task gates its operation on this lock,
/// so expiry is either already recorded or has a published cancellation before
/// any background work begins.
final class BackgroundTaskCancellationRelay: @unchecked Sendable {
    private struct State {
        var expired = false
        var cancel: (@Sendable () -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func makeTask<Success: Sendable>(
        operation: @escaping @Sendable () async -> Success
    ) -> Task<Success, Never> {
        state.withLock { state in
            let task = Task { [self] in
                // Task creation happens while the relay lock is held. This
                // first read cannot complete until cancellation is published
                // or prior expiry has cancelled the task.
                waitUntilPublished()
                return await operation()
            }
            if state.expired {
                task.cancel()
            } else {
                state.cancel = { task.cancel() }
            }
            return task
        }
    }

    private func waitUntilPublished() {
        state.withLock { _ in }
    }

    func expire() {
        let cancel = state.withLock { state -> (@Sendable () -> Void)? in
            guard !state.expired else { return nil }
            state.expired = true
            defer { state.cancel = nil }
            return state.cancel
        }
        cancel?()
    }

    func finish() {
        state.withLock { $0.cancel = nil }
    }
}

/// Tracks whether the foreground (SyncthingManager) owns the Syncthing lifecycle.
/// Both SyncthingManager and BackgroundSyncService coordinate through this lock
/// to prevent races where background stops a foreground-managed instance or vice versa.
/// Who owns the engine lifecycle right now — the one place the ownership
/// invariants live (#183, decision 040). Every transition goes through these
/// methods, so no caller can half-claim: the foreground claims before it
/// starts or adopts, a background stop is claimed before it runs, and the two
/// claims exclude each other.
struct SyncLifecycleState: Sendable {
    /// The foreground scene holds the engine lifecycle (start, stop, the
    /// one automatic restart of decision 009).
    private(set) var foregroundActive = false
    /// A background handler is stopping the engine right now. Set under the
    /// lock before the seconds-long stop runs outside it, so a foreground
    /// adoption landing in between is refused instead of attaching to an
    /// engine that is about to die.
    private(set) var backgroundStopInProgress = false

    enum ForegroundClaim: Equatable, Sendable {
        case claimed
        /// A background stop is in flight: adopt nothing, cold-start after it.
        case refusedStopInProgress
    }

    /// The foreground takes the lifecycle for a cold start. Always succeeds;
    /// `SyncthingManager.start()` then waits for an in-flight background stop
    /// to clear before it touches the bridge, and the claim keeps a new stop
    /// from beginning meanwhile.
    mutating func claimForegroundForStart() {
        foregroundActive = true
    }

    /// The foreground takes the lifecycle to adopt a running engine. Refused
    /// while a background stop is in flight — that engine is about to stop.
    mutating func claimForegroundForAdoption() -> ForegroundClaim {
        if backgroundStopInProgress {
            return .refusedStopInProgress
        }
        foregroundActive = true
        return .claimed
    }

    mutating func releaseForeground() {
        foregroundActive = false
    }

    enum BackgroundStopClaim: Equatable, Sendable {
        case claimed
        /// The foreground owns the lifecycle: its engine, not ours to stop.
        case refusedForegroundOwns
        /// Another background stop already holds the claim. It finishes the
        /// stop and releases the flag; a second holder would release it
        /// while the first stop still runs, and a foreground adoption could
        /// then attach to an engine that is still going down.
        case refusedAlreadyStopping
    }

    /// A background handler claims the right to stop (or stop and restart)
    /// the engine. Refused while the foreground owns the lifecycle and while
    /// another background stop holds the claim; the claim holds until
    /// `endBackgroundStop` and refuses foreground adoption meanwhile.
    mutating func beginBackgroundStop() -> BackgroundStopClaim {
        if foregroundActive { return .refusedForegroundOwns }
        if backgroundStopInProgress { return .refusedAlreadyStopping }
        backgroundStopInProgress = true
        return .claimed
    }

    mutating func endBackgroundStop() {
        backgroundStopInProgress = false
    }

    enum ForegroundStartClaim: Equatable, Sendable {
        /// The claim taken before the wait is still held.
        case held
        /// It was released while the start waited, but the scene is in the
        /// foreground again: the start takes the lifecycle back.
        case reclaimed
        /// Released while the start waited and the scene is not in the
        /// foreground: the engine belongs to the background handlers.
        case abandonedSceneLeftForeground
    }

    /// A cold start re-verifies its claim after waiting for an in-flight
    /// background stop. `claimForegroundForStart` runs before that wait, and
    /// `scenePhase == .background` releases the claim while it runs, so the
    /// claim is not still held by the time the bridge would be started. An
    /// engine started without it is one nobody owns: the next background
    /// handler may stop it right away while this manager polls it as running
    /// — the split #183 exists to close. `sceneForeground` decides between
    /// taking the lifecycle back (the scene returned inside the wait window,
    /// and that activation's own start was swallowed by this one) and leaving
    /// the engine to the background handlers.
    mutating func reclaimForegroundForStart(sceneForeground: Bool) -> ForegroundStartClaim {
        if foregroundActive { return .held }
        guard sceneForeground else { return .abandonedSceneLeftForeground }
        foregroundActive = true
        return .reclaimed
    }
}

/// Identity of one background handler run (#183). The single-flight records
/// which run leads, so a handler's expiration stops the engine only when its
/// own run is the leader — a follower's expiration cancels the follower and
/// nothing else.
final class BackgroundSyncRunToken: Sendable {}

/// Manages background sync via BGAppRefreshTask and BGContinuedProcessingTask.
enum BackgroundSyncService {

    static let appRefreshIdentifier = "eu.vaultsync.app.sync-refresh"
    static let continuedProcessingIdentifier = "eu.vaultsync.app.sync-continued"
    static let processingIdentifier = "eu.vaultsync.app.sync-processing"

    /// Shared lock coordinating Syncthing bridge start/stop across foreground and background.
    static let lifecycleLock = OSAllocatedUnfairLock(initialState: SyncLifecycleState())

    /// Single-flight admission: only one background sync — the leader — may
    /// drive the shared Syncthing instance at a time; a run admitted while the
    /// leader is in flight waits for it and reports the leader's result
    /// (#183). Distinct from `lifecycleLock`, which tracks who owns start/stop.
    private static let singleFlight = BackgroundSyncSingleFlight()

    /// Whether the scene is currently foreground-active. Drives conflict-banner
    /// behavior: while active, the in-app UI surfaces conflicts so no banner is
    /// posted and the foreground poll keeps the suppression baseline in sync;
    /// while inactive (including the ~30s post-background grace window, when the
    /// poll is still running) the baseline is frozen and silent-push handlers
    /// may post banners. This is NOT `lifecycleLock.foregroundActive`, which
    /// tracks bridge ownership and is released early on `.background`.
    private static let sceneActiveLock = OSAllocatedUnfairLock(initialState: false)

    /// Retains every system-delivered continued-processing handler until it
    /// exits so foreground cancellation reaches the executing Swift task, not
    /// only its pending scheduler request.
    private struct ContinuedProcessingHandlerState: Sendable {
        var nextToken: UInt64 = 0
        var tasks: [UInt64: Task<Void, Never>] = [:]
        var cancellationRequested = false
    }

    private static let continuedProcessingHandlerLock = OSAllocatedUnfairLock(
        initialState: ContinuedProcessingHandlerState()
    )

    static func setSceneActive(_ active: Bool) {
        sceneActiveLock.withLock { $0 = active }
    }

    static func isSceneActive() -> Bool {
        sceneActiveLock.withLock { $0 }
    }

    /// Guards the UIApplication background-task assertion used for the
    /// scene-phase grace period after the app leaves the foreground.
    private static let backgroundAssertionLock = OSAllocatedUnfairLock(
        initialState: UIBackgroundTaskIdentifier.invalid
    )

    /// Whether each background task type was successfully registered.
    /// Written once during app launch, read-only afterwards — safe without synchronization.
    nonisolated(unsafe) private(set) static var appRefreshRegistered = false
    nonisolated(unsafe) private(set) static var continuedProcessingRegistered = false
    nonisolated(unsafe) private(set) static var processingRegistered = false
    private static let lastSyncOutcomeStorageKey = "background-sync-last-outcome-v2"
    private static let legacyLastSyncOutcomeStorageKey = "background-sync-last-outcome-v1"
    static let lastSyncOutcomeDidChangeNotification = Notification.Name("BackgroundSyncLastOutcomeDidChange")

    /// Stable identifier for the conflict banner. Re-posting with the same id
    /// replaces the existing notification in place instead of stacking a fresh
    /// one each silent push (issue #10).
    private static let conflictNotificationIdentifier = "sync-conflict"
    /// Persisted distinct/visible conflict count last surfaced to the user.
    /// Used to suppress re-posting an unchanged count. Lives in
    /// `UserDefaults.standard`, which the in-process silent-push / BGTask
    /// handlers share with the foreground UI.
    private static let lastNotifiedConflictCountKey = "conflict-notification-last-count-v1"
    /// In-app toggle gating the conflict banner (Settings → Notifications).
    /// Defaults ON; an absent key must read as ON so existing installs are not
    /// silently muted after upgrade. Gates only the banner — never relay
    /// silent-push wake-ups, which do not depend on alert authorization.
    static let conflictNotificationsEnabledKey = "conflict-notifications-enabled-v1"

    struct SyncOutcome: Codable, Equatable, Sendable {
        let timestamp: Date
        let triggerReason: String
        let result: SyncResult
        let detail: String?
        /// Optional for backward-compatible decoding of outcomes persisted by
        /// older app versions. Only a fresh successful local file application
        /// sets this to true; idle/scan/index activity never does.
        let localDataProgressObserved: Bool?
    }

    // MARK: - Registration

    /// Register background task handlers. Must be called before app finishes launching.
    /// Registration may fail in the Simulator (ESRCH) — failures are non-fatal.
    static func registerTasks() {
        let refreshHandler: @Sendable (BGTask) -> Void = { task in
            guard let refreshTask = task as? BGAppRefreshTask else { return }
            let wrapped = UnsafeSendable(value: refreshTask)
            Task { await handleAppRefresh(task: wrapped.value) }
        }
        appRefreshRegistered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: appRefreshIdentifier,
            using: nil,
            launchHandler: refreshHandler
        )

        if !appRefreshRegistered {
            logger.warning("Failed to register app refresh task — background refresh unavailable")
        }

        let processingHandler: @Sendable (BGTask) -> Void = { task in
            guard let processingTask = task as? BGProcessingTask else { return }
            let wrapped = UnsafeSendable(value: processingTask)
            Task { await handleProcessing(task: wrapped.value) }
        }
        processingRegistered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: processingIdentifier,
            using: nil,
            launchHandler: processingHandler
        )

        if !processingRegistered {
            logger.warning("Failed to register processing task — overnight catch-up sync unavailable")
        }

        if #available(iOS 26.0, *) {
            let continuedHandler: @Sendable (BGTask) -> Void = { task in
                guard let processingTask = task as? BGContinuedProcessingTask else { return }
                startContinuedProcessingHandler(task: processingTask)
            }
            continuedProcessingRegistered = BGTaskScheduler.shared.register(
                forTaskWithIdentifier: continuedProcessingIdentifier,
                using: nil,
                launchHandler: continuedHandler
            )
        } else {
            continuedProcessingRegistered = false
        }

        if !continuedProcessingRegistered {
            logger.warning("Failed to register continued processing task — continued processing unavailable (expected in Simulator)")
        }

        logger.info("Background task registration complete (refresh=\(appRefreshRegistered), processing=\(processingRegistered), continued=\(continuedProcessingRegistered))")
    }

    // MARK: - Lifecycle lock / background assertion

    /// Release the foreground lifecycle lock. Call when the scene leaves the
    /// foreground so that silent-push and BGAppRefresh handlers can manage
    /// the Syncthing bridge. Without this, `performBackgroundSync` stays in
    /// `backgroundManaged=false` mode and never reconnects dead sockets.
    /// `SyncthingManager.start()` re-verifies its claim through this after
    /// waiting for an in-flight background stop (#183). The scene flag is
    /// read inside the lifecycle lock, so a `.background` landing between the
    /// two — it sets the flag first, then releases the claim — cannot leave a
    /// claim behind that nothing releases. Lock order is lifecycle -> scene,
    /// never the reverse.
    static func reclaimForegroundForStart() -> SyncLifecycleState.ForegroundStartClaim {
        lifecycleLock.withLock { $0.reclaimForegroundForStart(sceneForeground: isSceneActive()) }
    }

    static func releaseForegroundLifecycleLock() {
        lifecycleLock.withLock { $0.releaseForeground() }
        logger.info("Foreground lifecycle lock released")
    }

    /// Pure predicate: should the app trigger a foreground rescan when the
    /// scene returns to `.active`? True when the previous-background duration
    /// reaches `threshold`. Debounces brief Control-Center swipes that would
    /// otherwise spam rescans on every minor scene flip.
    static func shouldRescanOnForeground(
        now: Date,
        lastBackgroundedAt: Date?,
        threshold: TimeInterval
    ) -> Bool {
        guard let lastBackgroundedAt else { return false }
        return now.timeIntervalSince(lastBackgroundedAt) >= threshold
    }

    /// How the scene-activation handler should attach to the sync engine,
    /// given who is currently running. Pure so the branch matrix is
    /// unit-testable without the bridge (#60).
    enum SceneActivationAction: Equatable, Sendable {
        /// Engine not running: reset stale manager state if needed, then start.
        case coldStart
        /// Engine running but the manager never started it — a background
        /// handler brought it up in a background-launched process. Adopt it:
        /// restore manager state, start polling, then reconcile paths so
        /// accept decisions gate correctly (#60, decision 008).
        case adoptRunningEngine
        /// Engine running and manager attached: normal foreground return, at
        /// most a debounced rescan (`shouldRescanOnForeground`).
        case alreadyAttached
    }

    /// Pure decision for the `.active` scene-phase branch. Guarding on the
    /// bridge alone (the pre-#60 behavior) conflated `adoptRunningEngine`
    /// with `alreadyAttached`, so a bridge-running / manager-cold engine got
    /// neither polling nor a reconcile — and was later stopped under the
    /// active scene by the background handler's cleanup.
    static func sceneActivationAction(
        bridgeRunning: Bool,
        managerRunning: Bool
    ) -> SceneActivationAction {
        if !bridgeRunning { return .coldStart }
        return managerRunning ? .alreadyAttached : .adoptRunningEngine
    }

    /// Begin a UIApplication background-task assertion so iOS grants up to
    /// ~30 seconds of continued execution after the app is backgrounded.
    /// Without this the system can suspend the process within ~5s, severing
    /// Syncthing's peer connections before any scheduled BG task runs.
    /// Safe to call more than once — ends any previous assertion first.
    @MainActor
    static func beginBackgroundAssertion() {
        endBackgroundAssertion()
        let newID = UIApplication.shared.beginBackgroundTask(withName: "VaultSync-Background-Grace") {
            endBackgroundAssertion()
        }
        backgroundAssertionLock.withLock { $0 = newID }
        if newID == .invalid {
            logger.warning("beginBackgroundTask returned .invalid — iOS denied the assertion")
        } else {
            logger.info("Background assertion acquired (id=\(newID.rawValue))")
        }
    }

    /// End the UIApplication background-task assertion if one is active.
    /// Call when the scene becomes active again so iOS can reclaim resources.
    @MainActor
    static func endBackgroundAssertion() {
        let previous = backgroundAssertionLock.withLock { current -> UIBackgroundTaskIdentifier in
            let value = current
            current = .invalid
            return value
        }
        guard previous != .invalid else { return }
        UIApplication.shared.endBackgroundTask(previous)
        logger.info("Background assertion released (id=\(previous.rawValue))")
    }

    /// Wait until no background stop claim is held (#183). A cold start that
    /// runs into an in-flight stop would bounce off the bridge's "already
    /// running" or attach to the dying engine; the stop itself is bounded by
    /// the bridge's deadline, so this wait is bounded the same way.
    /// Returns false when the claim did not clear within `timeout`.
    static func waitForBackgroundStopToClear(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while lifecycleLock.withLock({ $0.backgroundStopInProgress }) {
            if Date() >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// The one background stop path (#183, decision 040): claims the stop
    /// under the lifecycle lock, stops outside it — a stop blocks for seconds
    /// and the lock is also taken on the main thread (decision 009) — and
    /// releases the claim. Returns false when the foreground owns the
    /// lifecycle and nothing was stopped.
    @discardableResult
    static func stopEngineIfBackgroundOwned(context: String) -> Bool {
        switch lifecycleLock.withLock({ $0.beginBackgroundStop() }) {
        case .claimed:
            break
        case .refusedForegroundOwns:
            logger.info("\(context, privacy: .public) — skipped engine stop (foreground owns lifecycle)")
            return false
        case .refusedAlreadyStopping:
            logger.info("\(context, privacy: .public) — skipped engine stop (another background stop is in flight)")
            return false
        }
        defer { lifecycleLock.withLock { $0.endBackgroundStop() } }
        if let stopError = SyncBridgeService.stopSyncthing() {
            logger.warning("\(context, privacy: .public) — engine stop overran its deadline: \(stopError, privacy: .public)")
        }
        logger.info("\(context, privacy: .public) — Syncthing stopped")
        return true
    }

    enum ClaimedRun<Value: Sendable>: Sendable {
        case ran(Value)
        case foregroundOwns
        case alreadyStopping
    }

    /// Runs `body` under one background stop claim (#183). The claim holds
    /// across every await inside, so a stop-then-start sequence (the forced
    /// silent-push restart) cannot be interleaved by a foreground start or
    /// adoption between its two halves — the two would end up as two owners
    /// of the restarted engine.
    static func withBackgroundStopClaim<Value: Sendable>(
        context: String,
        _ body: () async -> Value
    ) async -> ClaimedRun<Value> {
        switch lifecycleLock.withLock({ $0.beginBackgroundStop() }) {
        case .claimed:
            break
        case .refusedForegroundOwns:
            logger.info("\(context, privacy: .public) — skipped (foreground owns lifecycle)")
            return .foregroundOwns
        case .refusedAlreadyStopping:
            logger.info("\(context, privacy: .public) — skipped (another background stop is in flight)")
            return .alreadyStopping
        }
        defer { lifecycleLock.withLock { $0.endBackgroundStop() } }
        return .ran(await body())
    }

    // MARK: - Scheduling

    /// Schedule periodic background refresh (~15 min). Skips if no vaults configured.
    @MainActor
    static func scheduleAppRefresh() {
        guard appRefreshRegistered else { return }

        let hasAccess = BookmarkService.resolveBookmark(identifier: "obsidian-root") != nil
        guard hasAccess else {
            logger.info("No Obsidian directory configured, skipping refresh schedule")
            return
        }

        let request = BGAppRefreshTaskRequest(identifier: appRefreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)

        do {
            try BGTaskScheduler.shared.submit(request)
            logger.info("App refresh scheduled")
        } catch {
            logger.error("Could not schedule app refresh")
        }
    }

    /// Schedule the overnight catch-up sync. iOS runs it when conditions are
    /// right — typically while charging at night — with a multi-minute budget,
    /// unlike the ~30s BGAppRefreshTask. This is the safety net for catch-ups
    /// too large for the refresh/silent-push budget.
    @MainActor
    static func scheduleProcessing() {
        guard processingRegistered else { return }

        let hasAccess = BookmarkService.resolveBookmark(identifier: "obsidian-root") != nil
        guard hasAccess else {
            logger.info("No Obsidian directory configured, skipping processing schedule")
            return
        }

        let request = BGProcessingTaskRequest(identifier: processingIdentifier)
        request.requiresNetworkConnectivity = true
        // Charger-time only: the long catch-up must never cost battery.
        request.requiresExternalPower = true
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)

        do {
            try BGTaskScheduler.shared.submit(request)
            logger.info("Processing task scheduled")
        } catch {
            logger.error("Could not schedule processing task")
        }
    }

    /// Submit continued processing for active sync. Call from foreground only.
    @MainActor
    static func submitContinuedProcessing() {
        guard continuedProcessingRegistered else { return }

        if #available(iOS 26.0, *) {
            let request = BGContinuedProcessingTaskRequest(
                identifier: continuedProcessingIdentifier,
                title: L10n.tr("Syncing Vault"),
                subtitle: L10n.tr("Synchronizing your Obsidian vault…")
            )

            do {
                continuedProcessingHandlerLock.withLock {
                    $0.cancellationRequested = false
                }
                try BGTaskScheduler.shared.submit(request)
                logger.info("Continued processing submitted")
            } catch {
                logger.error("Could not submit continued processing")
            }
        } else {
            return
        }
    }

    /// Cancel pending continued processing task.
    @MainActor
    static func cancelContinuedProcessing() {
        let executingTasks = continuedProcessingHandlerLock.withLock { state in
            state.cancellationRequested = true
            return Array(state.tasks.values)
        }
        for task in executingTasks {
            task.cancel()
        }

        guard continuedProcessingRegistered else { return }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: continuedProcessingIdentifier)
    }

    // MARK: - Notifications

    /// Request notification permission for background conflict alerts.
    @discardableResult
    static func requestNotificationPermission() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            logger.error("Notification permission request failed")
            return false
        }
    }

    /// Whether iOS will actually present a conflict alert banner. Affects ONLY
    /// the banner — silent (content-available) pushes used by Cloud Relay are
    /// delivered regardless, so this is surfaced as informational and never as a
    /// relay/APNs failure.
    enum AlertBannerStatus: Sendable {
        case allowed   // authorized AND banners enabled
        case denied    // denied, or banners explicitly turned off
        case unknown   // not determined / provisional / not supported
    }

    /// Resolve the real banner capability from UNNotificationSettings. Authorized
    /// is not enough on its own — the user can keep authorization but switch
    /// "Banners" off in iOS Settings (`alertSetting == .disabled`).
    static func alertBannerStatus() async -> AlertBannerStatus {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .denied:
            return .denied
        case .authorized:
            switch settings.alertSetting {
            case .enabled:
                return .allowed
            case .disabled:
                return .denied
            default:
                return .unknown
            }
        case .notDetermined, .provisional, .ephemeral:
            // Not requested by VaultSync (full alert auth is asked via the
            // post-first-sync explainer card, #69); provisional/ephemeral
            // deliver quietly, not as banners.
            return .unknown
        @unknown default:
            return .unknown
        }
    }

    /// What to do with the conflict banner given the current conflict count and
    /// the count last surfaced to the user. Pure and deterministic so the
    /// suppression logic can be unit-tested without the bridge.
    enum ConflictNotificationAction: Equatable, Sendable {
        /// Count rose since last notification — post audibly (genuinely new).
        case alert
        /// Count fell but conflicts remain — refresh the banner quietly.
        case updateQuiet
        /// Count is unchanged — leave the existing banner untouched (no spam).
        case suppress
        /// No conflicts remain — remove the banner.
        case clear
    }

    static func conflictNotificationAction(
        currentCount current: Int,
        lastNotifiedCount last: Int
    ) -> ConflictNotificationAction {
        if current <= 0 { return .clear }
        if current > last { return .alert }
        if current < last { return .updateQuiet }
        return .suppress
    }

    /// Re-baseline conflict-notification suppression to what the user can
    /// currently see in the app, and clear the banner when no conflicts remain.
    /// Called from the foreground poll so (a) a banner the user has already seen
    /// is not re-alerted in the background, and (b) a brand-new conflict that
    /// appears after a full resolve still alerts instead of being treated as a
    /// "decrease" against a stale high-water mark.
    @MainActor
    static func reconcileConflictNotificationBaseline(currentCount: Int) {
        // Only re-baseline while the scene is genuinely active. During the ~30s
        // post-background grace window the foreground poll keeps running; if it
        // silently bumped the baseline there, a conflict that arrived in that
        // window would be read as "unchanged" by the next silent push and never
        // alert. Freezing the baseline keeps such a conflict a genuine rise.
        guard isSceneActive() else { return }

        let normalized = max(0, currentCount)
        // Skip the write/IPC entirely when nothing changed — the 2s poll would
        // otherwise hit usernotificationsd every tick in the zero-conflict case.
        guard normalized != UserDefaults.standard.integer(forKey: lastNotifiedConflictCountKey) else { return }

        UserDefaults.standard.set(normalized, forKey: lastNotifiedConflictCountKey)
        if normalized == 0 {
            UNUserNotificationCenter.current().removeDeliveredNotifications(
                withIdentifiers: [conflictNotificationIdentifier]
            )
        }
    }

    // MARK: - Shared Sync Logic

    /// Result of a background sync operation.
    enum SyncResult: String, Codable, Sendable {
        case synced
        case alreadyIdle
        case noBookmarkAccess
        case noFoldersConfigured
        case bridgeStartFailed
        case notIdleBeforeDeadline
        case failed
        /// The run stopped early because a folder is in a terminal error state
        /// (nothing more could sync). NOT a timeout — the folder error surfaces
        /// via the in-app Sync Issues panel, so this must not raise a misleading
        /// "Timed Out" issue, but it is also not a clean success: the widget
        /// should still reflect the error rather than a green idle state.
        case settledWithFolderError

        var isSuccessful: Bool {
            switch self {
            case .synced, .alreadyIdle:
                return true
            case .noBookmarkAccess, .noFoldersConfigured, .bridgeStartFailed, .notIdleBeforeDeadline, .failed, .settledWithFolderError:
                return false
            }
        }

        var shouldSurfaceIssue: Bool {
            switch self {
            case .synced, .alreadyIdle, .settledWithFolderError:
                return false
            case .noBookmarkAccess, .noFoldersConfigured, .bridgeStartFailed, .notIdleBeforeDeadline, .failed:
                return true
            }
        }

        var issueTitle: String {
            switch self {
            case .noBookmarkAccess:
                return L10n.tr("Background Run Could Not Access Obsidian")
            case .noFoldersConfigured:
                return L10n.tr("Background Run Found No Vaults")
            case .bridgeStartFailed:
                return L10n.tr("Background Run Could Not Start")
            case .notIdleBeforeDeadline:
                return L10n.tr("Background Run Timed Out")
            case .failed:
                return L10n.tr("Background Run Failed")
            case .synced, .alreadyIdle, .settledWithFolderError:
                return L10n.tr("Background Run Completed")
            }
        }

        var issueMessage: String {
            switch self {
            case .noBookmarkAccess:
                return L10n.tr("VaultSync could not restore bookmark access for the Obsidian folder during a background run.")
            case .noFoldersConfigured:
                return L10n.tr("No Syncthing folders were available to sync in the background.")
            case .bridgeStartFailed:
                return L10n.tr("The embedded Syncthing bridge did not start for a background run.")
            case .notIdleBeforeDeadline:
                return L10n.tr("The background run did not reach an idle folder state before the iOS deadline.")
            case .failed:
                return L10n.tr("The background run ended with an unexpected failure.")
            case .synced:
                return L10n.tr("The background run completed and reached idle.")
            case .alreadyIdle:
                return L10n.tr("The background run found the folders already idle.")
            case .settledWithFolderError:
                return L10n.tr("The background run settled with at least one folder in an error state.")
            }
        }

        var remediation: String {
            switch self {
            case .noBookmarkAccess:
                return L10n.tr("Reconnect your Obsidian folder access in VaultSync, then run a foreground rescan.")
            case .noFoldersConfigured:
                // True for all three ways of finding none (#210): before
                // the first vault, and when the engine was stopped or its
                // list unreadable while the vaults are there.
                return L10n.tr("If this iPhone has no vault yet, accept or create a shared vault. If your vaults are there, open VaultSync — this goes away once it lists them.")
            case .bridgeStartFailed:
                return L10n.tr("Open VaultSync once to restart Syncthing, then retry.")
            case .notIdleBeforeDeadline:
                return L10n.tr("Open VaultSync to allow a longer foreground sync session.")
            case .failed:
                return L10n.tr("Retry from the app and review relay/background diagnostics in Settings.")
            case .synced, .alreadyIdle, .settledWithFolderError:
                return L10n.tr("No action needed.")
            }
        }
    }

    static func lastSyncOutcome(defaults: UserDefaults = .standard) -> SyncOutcome? {
        if let data = defaults.data(forKey: lastSyncOutcomeStorageKey),
           let decoded = try? JSONDecoder().decode(SyncOutcome.self, from: data) {
            defaults.removeObject(forKey: legacyLastSyncOutcomeStorageKey)
            return decoded
        }
        guard let data = defaults.data(forKey: legacyLastSyncOutcomeStorageKey) else {
            return nil
        }
        guard let legacy = try? JSONDecoder().decode(SyncOutcome.self, from: data) else {
            defaults.removeObject(forKey: legacyLastSyncOutcomeStorageKey)
            return nil
        }
        // v1 could contain a raw bridge error with local paths. Preserve only
        // the safe operational shape for existing users; never surface or copy
        // its free-form detail into the v2 record.
        let safeReason: String
        switch legacy.triggerReason {
        case "silent-push", "app-refresh", "processing":
            safeReason = legacy.triggerReason
        default:
            safeReason = "background"
        }
        let sanitized = SyncOutcome(
            timestamp: legacy.timestamp,
            triggerReason: safeReason,
            result: legacy.result,
            detail: nil,
            localDataProgressObserved: nil
        )
        if let encoded = try? JSONEncoder().encode(sanitized) {
            defaults.set(encoded, forKey: lastSyncOutcomeStorageKey)
        }
        defaults.removeObject(forKey: legacyLastSyncOutcomeStorageKey)
        return sanitized
    }

    /// Perform a background sync cycle. Manages Syncthing lifecycle if not already running.
    /// Used by BGAppRefreshTask handler and Silent Push handler.
    static func performBackgroundSync(
        reason: String,
        maxDuration: TimeInterval = 25,
        runToken: BackgroundSyncRunToken? = nil
    ) async -> SyncResult {
        await BackgroundSecurityScopedAccess.withRunOwnedLease { managedAccess, accessOwner in
            await performBackgroundSyncRun(
                reason: reason,
                maxDuration: maxDuration,
                runToken: runToken,
                managedAccess: managedAccess,
                accessOwner: accessOwner
            )
        }
    }

    private static func performBackgroundSyncRun(
        reason: String,
        maxDuration: TimeInterval,
        runToken: BackgroundSyncRunToken?,
        managedAccess: BackgroundSecurityScopedAccess,
        accessOwner: SecurityScopedLeaseOwner
    ) async -> SyncResult {
        logger.info("Background sync starting (reason=\(reason))")
        trace("Starting background sync (reason=\(reason), maxDuration=\(Int(maxDuration))s).")

        // Single-flight: a second concurrent background wake-up must not drive
        // the shared Syncthing instance while another sync is mid-flight — one
        // task's expiration/cleanup could stop the bridge under the other and
        // silently abort a transfer. The follower nudges a rescan so its
        // changes reach the leader's run, then waits and reports the leader's
        // result — never a stand-in success of its own (#183, decision 029).
        let entry = await singleFlight.enter(token: runToken, onFollow: {
            logger.info("Background sync already in flight — waiting for the leader (reason=\(reason))")
            trace("Concurrent background sync coalesced (reason=\(reason)); nudging rescan, mirroring the leader.")
            if SyncBridgeService.isRunning() {
                askFolderRescans()
            }
        })
        switch entry {
        case .leader:
            break
        case .follower(let leaderResult):
            guard let leaderResult else {
                trace("Coalesced background sync cancelled before the leader finished.")
                return .failed
            }
            trace("Coalesced background sync mirrors the leader: \(leaderResult.rawValue).")
            return leaderResult
        }

        let result = await performBackgroundSyncLeader(
            reason: reason,
            maxDuration: maxDuration,
            managedAccess: managedAccess,
            accessOwner: accessOwner
        )
        singleFlight.finish(result)
        return result
    }

    /// The leader's run: owns the engine for this cycle when nobody else does.
    private static func performBackgroundSyncLeader(
        reason: String,
        maxDuration: TimeInterval,
        managedAccess: BackgroundSecurityScopedAccess,
        accessOwner: SecurityScopedLeaseOwner
    ) async -> SyncResult {
        let syncStartedAt = Date()
        var telemetryEventCursor = latestBridgeEventID()
        let syncStartEventCursor = telemetryEventCursor

        if Task.isCancelled {
            return completeCancelledSync(
                reason: reason,
                startedAt: syncStartedAt,
                initialEventCursor: syncStartEventCursor
            )
        }

        // Lifecycle decisions run through the injectable guard core — the
        // decision logic and its read-timing are pinned by unit tests (#61).
        let guards = BackgroundSyncGuards(environment: .live)

        let alreadyRunning = guards.bridgeSnapshot()
        trace("Bridge state before sync: running=\(alreadyRunning).")
        if BackgroundSyncGuards.shouldRescanAtStart(bridgeAlreadyRunning: alreadyRunning) {
            logger.info("Syncthing is running: rescanning every folder")
            switch await BackgroundSyncGuards.rescan(until: syncStartedAt.addingTimeInterval(maxDuration), {
                await requestFolderRescans()
            }) {
            case .finished(let rescanCount):
                trace("Rescanned \(rescanCount) folder(s) of the running engine.")
            case .folderListUnreadable:
                trace("Rescan skipped: folder decode failed.")
            case .stillScanning:
                trace("Rescans still running at the run's deadline.")
            }
            traceRelevantBridgeEvents(since: &telemetryEventCursor, label: "after-start-rescan")
        }

        // Check lifecycle lock: skip start/stop if foreground owns the instance.
        let ownership = guards.lifecycleOwnership(bridgeAlreadyRunning: alreadyRunning)
        var ownsLifecycle = ownership.backgroundOwns
        trace("Lifecycle ownership: foregroundOwns=\(ownership.foregroundOwns), backgroundOwns=\(ownsLifecycle).")

        if ownsLifecycle {
            guard managedAccess.ensureAccess(using: {
                restoreBookmarkAccess(owner: accessOwner)
            }) else {
                logger.info("No bookmarks restored")
                trace("Bookmark restore failed: no security-scoped access available.")
                return completeSync(
                    reason: reason,
                    result: .noBookmarkAccess,
                    detail: L10n.tr("No security-scoped bookmark access was available."),
                    startedAt: syncStartedAt,
                    initialEventCursor: syncStartEventCursor
                )
            }
            trace("Managed security-scoped access restored.")

            if Task.isCancelled {
                return completeCancelledSync(
                    reason: reason,
                    startedAt: syncStartedAt,
                    initialEventCursor: syncStartEventCursor
                )
            }

            let configDir = syncthingConfigDir()
            let err = SyncBridgeService.startSyncthing(configDir: configDir)
            if let err, !err.isEmpty, !SyncBridgeService.isRunning() {
                logger.error("Background bridge start failed")
                trace("Bridge start failed.")
                return completeSync(
                    reason: reason,
                    result: .bridgeStartFailed,
                    detail: L10n.tr("The embedded sync engine could not start."),
                    startedAt: syncStartedAt,
                    initialEventCursor: syncStartEventCursor
                )
            }
            trace("Bridge start requested for background-owned sync.")
        }

        let waitedFolderAvailability = await waitForAnyFolders(maxWait: 3)
        guard let folderAvailability = waitedFolderAvailability, !Task.isCancelled else {
            let completion = completeCancelledSync(
                reason: reason,
                startedAt: syncStartedAt,
                initialEventCursor: syncStartEventCursor
            )
            if ownsLifecycle { cleanupBackgroundManaged() }
            return completion
        }
        trace("Folder availability check completed: \(folderAvailability).")
        traceFolderStatuses(label: "post-folder-availability")
        if let noVaultsDetail = folderAvailability.noVaultsDetail {
            let completion = completeSync(
                reason: reason,
                result: .noFoldersConfigured,
                detail: noVaultsDetail,
                startedAt: syncStartedAt,
                initialEventCursor: syncStartEventCursor
            )
            if ownsLifecycle {
                cleanupBackgroundManaged()
            }
            return completion
        }

        if ownsLifecycle {
            // Re-point any folder whose stored absolute path went stale after an
            // iOS container change, before syncing against it (issue #25).
            FolderPathReconciler.reconcileLive(obsidianRoot: managedAccess.url?.path)
        }

        var progressTracker = reason == "silent-push"
            ? SilentPushProgressTracker(lastEventID: syncStartEventCursor, startedAt: syncStartedAt)
            : nil
        if progressTracker != nil {
            trace("Silent push local-progress tracking started.")
        }
        var forcedRestartPerformed = false

        if reason == "silent-push" {
            let sawWakeEvidence = await waitForSilentPushWakeEvidence(maxWait: 4)
            if Task.isCancelled {
                let completion = completeCancelledSync(
                    reason: reason,
                    startedAt: syncStartedAt,
                    initialEventCursor: syncStartEventCursor
                )
                if ownsLifecycle { cleanupBackgroundManaged() }
                return completion
            }
            trace("Silent push wake evidence: \(sawWakeEvidence).")
            traceRelevantBridgeEvents(since: &telemetryEventCursor, label: "post-wake-evidence-window")
            traceFolderStatuses(label: "post-wake-evidence-window")
            // The guard re-reads the lifecycle lock at decision time — the
            // cycle-start snapshot goes stale exactly when the user opens
            // the app mid-push and the foreground adopts the running engine
            // (#60); see BackgroundSyncGuards.
            if guards.shouldForceRestartForSilentPush(sawWakeEvidence: sawWakeEvidence) {
                logger.warning("Silent push showed no peer/sync activity after rescan — forcing Syncthing restart")
                trace("No wake evidence after rescan. Forcing Syncthing restart.")
                // Security-scope ownership is independent: reuse this run's
                // token, or acquire exactly one before stopping/restarting.
                // Do not adopt lifecycle ownership until the restart will
                // actually begin; a pre-restart failure must not stop an
                // already-running engine this cycle did not start.
                guard managedAccess.ensureAccess(using: {
                    restoreBookmarkAccess(owner: accessOwner)
                }) else {
                    trace("Forced restart could not restore bookmark access.")
                    let completion = completeSync(
                        reason: reason,
                        result: .bridgeStartFailed,
                        detail: L10n.tr("No security-scoped bookmark access was available."),
                        startedAt: syncStartedAt,
                        initialEventCursor: syncStartEventCursor
                    )
                    if ownsLifecycle {
                        cleanupBackgroundManaged()
                    }
                    return completion
                }

                if Task.isCancelled {
                    let completion = completeCancelledSync(
                        reason: reason,
                        startedAt: syncStartedAt,
                        initialEventCursor: syncStartEventCursor
                    )
                    if ownsLifecycle {
                        cleanupBackgroundManaged()
                    }
                    return completion
                }

                let restart = await forceRestartForSilentPush()
                if Task.isCancelled {
                    let completion = completeCancelledSync(
                        reason: reason,
                        startedAt: syncStartedAt,
                        initialEventCursor: syncStartEventCursor
                    )
                    cleanupBackgroundManaged()
                    return completion
                }
                switch restart {
                case .restarted:
                    // The stop and start both ran under this cycle's claim:
                    // background owns the engine from here on.
                    ownsLifecycle = true
                case .foregroundOwns:
                    // The foreground claimed the lifecycle between the guard's
                    // re-read and the stop claim (#183): the engine keeps
                    // running under the foreground; observe it, never own it.
                    trace("Forced restart skipped: the foreground took the lifecycle.")
                    ownsLifecycle = false
                case .failed(let detail):
                    trace("Forced restart failed.")
                    let completion = completeSync(
                        reason: reason,
                        result: .bridgeStartFailed,
                        detail: detail ?? L10n.tr("Forced silent-push restart failed."),
                        startedAt: syncStartedAt,
                        initialEventCursor: syncStartEventCursor
                    )
                    cleanupBackgroundManaged()
                    return completion
                }

                forcedRestartPerformed = restart == .restarted
                progressTracker?.requiresLocalDataProgress = true
                progressTracker?.lastEventID = latestBridgeEventID()
                trace("Forced restart succeeded. Background now owns lifecycle=\(ownsLifecycle).")
                trace("Silent push local-progress tracking reset after forced restart.")

                let waitedRecoveredFolders = await waitForAnyFolders(maxWait: 3)
                guard let recoveredFolders = waitedRecoveredFolders, !Task.isCancelled else {
                    let completion = completeCancelledSync(
                        reason: reason,
                        startedAt: syncStartedAt,
                        initialEventCursor: syncStartEventCursor
                    )
                    cleanupBackgroundManaged()
                    return completion
                }
                trace("Post-restart folder availability: \(recoveredFolders).")
                trace("Managed security-scoped access retained after restart.")
                traceFolderStatuses(label: "post-forced-restart")
                // The restart's own wording names the verified-empty case; a
                // stopped engine or an unreadable list says which it was (#210).
                let restartNoVaultsDetail: String?
                switch recoveredFolders {
                case .configured:
                    restartNoVaultsDetail = nil
                case .verifiedEmpty:
                    restartNoVaultsDetail = L10n.tr("No folders were available after forced silent-push restart.")
                case .engineStopped, .unreadable:
                    restartNoVaultsDetail = recoveredFolders.noVaultsDetail
                }
                if let detail = restartNoVaultsDetail {
                    let completion = completeSync(
                        reason: reason,
                        result: .noFoldersConfigured,
                        detail: detail,
                        startedAt: syncStartedAt,
                        initialEventCursor: syncStartEventCursor
                    )
                    if ownsLifecycle {
                        cleanupBackgroundManaged()
                    }
                    return completion
                }

                if ownsLifecycle {
                    FolderPathReconciler.reconcileLive(obsidianRoot: managedAccess.url?.path)
                }

                switch await BackgroundSyncGuards.rescan(until: syncStartedAt.addingTimeInterval(maxDuration), {
                    await requestFolderRescans()
                }) {
                case .finished(let rescanCount):
                    trace("Post-restart local rescan requested for \(rescanCount) folder(s).")
                case .folderListUnreadable:
                    trace("Post-restart local rescan skipped because folder decode failed.")
                case .stillScanning:
                    trace("Post-restart rescans still running at the run's deadline.")
                }
                traceRelevantBridgeEvents(since: &telemetryEventCursor, label: "after-post-restart-rescan")
            }
        }

        let setupProgressSnapshot = progressTracker?.poll()

        if allFoldersIdle() && !(progressTracker?.requiresLocalDataProgress == true) {
            trace("Folders already idle after setup checks.")
            // Surface conflicts on the fast idle path too — a small change that
            // conflicts and settles before the deadline loop would otherwise
            // skip notification. Must run BEFORE cleanup stops the bridge, since
            // the conflict scan reads through it. notifyConflictsIfAny is
            // internally gated (foreground/toggle/suppression), so it's cheap.
            await notifyConflictsIfAny()
            if Task.isCancelled {
                let completion = completeCancelledSync(
                    reason: reason,
                    startedAt: syncStartedAt,
                    initialEventCursor: syncStartEventCursor
                )
                if ownsLifecycle { cleanupBackgroundManaged() }
                return completion
            }
            let completion = completeSync(
                reason: reason,
                result: .alreadyIdle,
                detail: nil,
                startedAt: syncStartedAt,
                initialEventCursor: syncStartEventCursor,
                localDataProgressObserved: setupProgressSnapshot?.sawLocalDataProgress == true
            )
            if ownsLifecycle {
                cleanupBackgroundManaged()
            }
            return completion
        }

        // Budget the wait from sync START, not from "now": the silent-push setup
        // above (folder availability, wake-evidence window, optional forced
        // restart) already consumed part of iOS's ~30s content-available budget.
        // An absolute deadline keeps total wall-clock under budget so overruns
        // don't get future wake-ups throttled.
        let deadline = syncStartedAt.addingTimeInterval(maxDuration)
        trace("Waiting for idle state until deadline.")
        while SyncBridgeService.isRunning() && Date() < deadline {
            if Task.isCancelled { break }
            try? await Task.sleep(for: .milliseconds(500))
            // Stop as soon as no folder can make further progress — either all
            // idle, or a folder is stuck in a terminal error state. Without the
            // error case a single stuck folder spins out the whole deadline.
            let settled = allFoldersSettledOrErrored()
            if var tracker = progressTracker {
                let snapshot = tracker.poll()
                progressTrackerTraceIfNeeded(snapshot)
                if settled && !snapshot.requiresLocalDataProgress {
                    progressTracker = tracker
                    break
                }
                progressTracker = tracker
            } else if settled {
                break
            }
        }

        let idle = allFoldersIdle()
        let settledWithError = !idle && allFoldersSettledOrErrored()
        let progressSnapshot = progressTracker?.poll()
        if let progressSnapshot {
            progressTrackerTraceIfNeeded(progressSnapshot)
        }
        trace("Deadline reached or idle observed. idle=\(idle).")
        traceRelevantBridgeEvents(since: &telemetryEventCursor, label: "pre-completion")
        traceFolderStatuses(label: "pre-completion")
        if idle {
            await notifyConflictsIfAny()
        }

        let result: SyncResult
        let detail: String?
        if Task.isCancelled {
            result = .failed
            detail = SyncResult.failed.issueMessage
        } else if let progressSnapshot, forcedRestartPerformed, progressSnapshot.requiresLocalDataProgress {
            result = .failed
            detail = L10n.tr("Silent push restarted Syncthing, but no real sync progress was observed before the app returned to idle.")
        } else if idle {
            result = .synced
            detail = nil
        } else if settledWithError {
            // Stopped because a folder is in a terminal error state, not because
            // we ran out of time. The folder error surfaces via the in-app Sync
            // Issues panel; don't raise a misleading "Background Run Timed Out",
            // but don't report a clean success either (the widget should still
            // reflect the error, not a green idle state).
            result = .settledWithFolderError
            detail = L10n.tr("The background run settled with at least one folder in an error state.")
        } else {
            result = .notIdleBeforeDeadline
            detail = L10n.fmt("Sync did not reach idle before %ds deadline.", Int(maxDuration))
        }
        let completion = completeSync(
            reason: reason,
            result: result,
            detail: detail,
            startedAt: syncStartedAt,
            initialEventCursor: syncStartEventCursor,
            localDataProgressObserved: progressSnapshot?.sawLocalDataProgress == true
        )
        // Only stop if we started it and foreground hasn't taken over.
        if ownsLifecycle {
            cleanupBackgroundManaged()
        }
        return completion
    }

    // MARK: - BGAppRefreshTask Handler

    private static func handleAppRefresh(task: BGAppRefreshTask) async {
        logger.info("Background refresh starting")
        await MainActor.run {
            scheduleAppRefresh()
        }

        let cancellationRelay = BackgroundTaskCancellationRelay()
        let runToken = BackgroundSyncRunToken()
        task.expirationHandler = {
            cancellationRelay.expire()
            // Only the single-flight leader owns the engine for this cycle;
            // a follower's expiration ends the follower and nothing else —
            // the leader's transfer keeps its engine (#183).
            guard singleFlight.isLeader(runToken) else {
                logger.info("Background refresh expired — follower run, engine left to the leader")
                return
            }
            stopEngineIfBackgroundOwned(context: "Background refresh expired")
        }

        let syncTask = cancellationRelay.makeTask {
            await performBackgroundSync(reason: "app-refresh", runToken: runToken)
        }
        let result = await syncTask.value
        cancellationRelay.finish()
        task.setTaskCompleted(success: result.isSuccessful)
    }

    // MARK: - BGProcessingTask Handler

    /// Overnight catch-up: the same sync cycle as app refresh, but with the
    /// multi-minute budget BGProcessingTask grants (charging + network
    /// required). If iOS expires the task before our own deadline, the
    /// expiration handler stops the bridge and the wait loop exits on
    /// isRunning() == false.
    private static func handleProcessing(task: BGProcessingTask) async {
        logger.info("Background processing starting")
        await MainActor.run {
            scheduleProcessing()
        }

        let cancellationRelay = BackgroundTaskCancellationRelay()
        let runToken = BackgroundSyncRunToken()
        task.expirationHandler = {
            cancellationRelay.expire()
            // Only the single-flight leader owns the engine for this cycle;
            // a follower's expiration ends the follower and nothing else —
            // the leader's transfer keeps its engine (#183).
            guard singleFlight.isLeader(runToken) else {
                logger.info("Background processing expired — follower run, engine left to the leader")
                return
            }
            stopEngineIfBackgroundOwned(context: "Background processing expired")
        }

        let syncTask = cancellationRelay.makeTask {
            await performBackgroundSync(reason: "processing", maxDuration: 180, runToken: runToken)
        }
        let result = await syncTask.value
        cancellationRelay.finish()
        task.setTaskCompleted(success: result.isSuccessful)
    }

    // MARK: - BGContinuedProcessingTask Handler

    /// Pure #146 state machine. The live BGTask handler and deterministic tests
    /// share this decision boundary; a terminal effect is emitted exactly once.
    struct ContinuedProcessingRun: Sendable {
        enum FolderSnapshot: Equatable, Sendable {
            case unreadable
            case readable(folderIDs: Set<String>, settlements: [String: FolderSettlement])
        }

        struct Observation: Equatable, Sendable {
            let engineRunning: Bool
            let sceneActive: Bool
            let folders: FolderSnapshot
        }

        enum Event: Equatable, Sendable {
            case observed(Observation)
            case conflictInspectionFinished(token: UInt64, observation: Observation)
            case expired(sceneActive: Bool)
            case cancelled(sceneActive: Bool)
        }

        enum Failure: String, Equatable, Sendable {
            case engineDied
            case noFolders
            case unreadableFolders
            case folderError
            case expectedFolderMissing
            case folderSetChanged
            case expired
            case foregroundTakeover
            case cancelled
        }

        enum Completion: Equatable, Sendable {
            case success
            case failure(Failure)

            var isSuccessful: Bool {
                self == .success
            }

            var logValue: String {
                switch self {
                case .success:
                    return "success"
                case let .failure(reason):
                    return "failure-\(reason.rawValue)"
                }
            }
        }

        enum Effect: Equatable, Sendable {
            case wait
            case inspectConflicts(token: UInt64)
            case complete(Completion)
        }

        private enum Phase: Equatable, Sendable {
            case waiting
            case inspectingConflicts(UInt64)
            case terminal(Completion)
        }

        private var phase: Phase = .waiting
        // Captured from the first readable observation and never narrowed: a
        // folder disappearing mid-run cannot vanish from the success proof.
        private var expectedFolderIDs: Set<String>?
        private var nextConflictToken: UInt64 = 0

        init() {}

        var isTerminal: Bool {
            if case .terminal = phase { return true }
            return false
        }

        mutating func receive(_ event: Event) -> [Effect] {
            if case .terminal = phase { return [] }
            return receiveWhileActive(event)
        }

        private mutating func receiveWhileActive(_ event: Event) -> [Effect] {
            switch event {
            case let .observed(observation):
                guard case .waiting = phase else { return [] }
                return evaluate(observation, conflictInspectionCompleted: false)

            case let .conflictInspectionFinished(token, observation):
                guard case .inspectingConflicts(token) = phase else { return [] }
                return evaluate(observation, conflictInspectionCompleted: true)

            case let .expired(sceneActive):
                return finish(.failure(sceneActive ? .foregroundTakeover : .expired))

            case let .cancelled(sceneActive):
                return finish(.failure(sceneActive ? .foregroundTakeover : .cancelled))
            }
        }

        private mutating func evaluate(
            _ observation: Observation,
            conflictInspectionCompleted: Bool
        ) -> [Effect] {
            // Scene activation is the takeover signal. The lifecycle lock only
            // controls who may stop the engine and can still be false while the
            // foreground is attaching to an already-running instance.
            if observation.sceneActive {
                return finish(.failure(.foregroundTakeover))
            }
            if !observation.engineRunning {
                return finish(.failure(.engineDied))
            }

            guard case let .readable(folderIDs, settlements) = observation.folders else {
                return finish(.failure(.unreadableFolders))
            }
            if expectedFolderIDs == nil {
                expectedFolderIDs = folderIDs
            }
            guard let expectedFolderIDs, !expectedFolderIDs.isEmpty else {
                return finish(.failure(.noFolders))
            }
            guard expectedFolderIDs.isSubset(of: folderIDs) else {
                return finish(.failure(.expectedFolderMissing))
            }
            guard folderIDs == expectedFolderIDs else {
                return finish(.failure(.folderSetChanged))
            }
            guard expectedFolderIDs.isSubset(of: Set(settlements.keys)) else {
                return finish(.failure(.unreadableFolders))
            }

            let expectedSettlements = expectedFolderIDs.compactMap { settlements[$0] }
            if expectedSettlements.contains(.errored) {
                return finish(.failure(.folderError))
            }
            guard expectedSettlements.allSatisfy({ $0 == .idle }) else {
                phase = .waiting
                return [.wait]
            }

            if conflictInspectionCompleted {
                return finish(.success)
            }
            nextConflictToken &+= 1
            phase = .inspectingConflicts(nextConflictToken)
            return [.inspectConflicts(token: nextConflictToken)]
        }

        private mutating func finish(_ completion: Completion) -> [Effect] {
            phase = .terminal(completion)
            return [.complete(completion)]
        }
    }

    @available(iOS 26.0, *)
    private static func startContinuedProcessingHandler(task: BGContinuedProcessingTask) {
        let taskBox = UnsafeSendable(value: task)
        continuedProcessingHandlerLock.withLock { state in
            state.nextToken &+= 1
            let token = state.nextToken
            let handler = Task {
                await handleContinuedProcessing(task: taskBox.value)
                continuedProcessingHandlerLock.withLock { state in
                    state.tasks[token] = nil
                }
            }
            state.tasks[token] = handler
            if state.cancellationRequested {
                handler.cancel()
            }
        }
    }

    @available(iOS 26.0, *)
    private static func continuedProcessingCompletion(
        in effects: [ContinuedProcessingRun.Effect]
    ) -> ContinuedProcessingRun.Completion? {
        guard let effect = effects.first,
              case let .complete(completion) = effect else {
            return nil
        }
        return completion
    }

    @available(iOS 26.0, *)
    private static func completeContinuedProcessing(
        _ completion: ContinuedProcessingRun.Completion,
        task: BGContinuedProcessingTask
    ) {
        if completion.isSuccessful {
            task.progress.completedUnitCount = 100
        }
        task.setTaskCompleted(success: completion.isSuccessful)
        logger.info("Continued processing completed (result=\(completion.logValue, privacy: .public))")
    }

    private static func stopContinuedProcessingEngineIfBackgroundOwned() {
        guard !isSceneActive() else {
            logger.info("Continued processing termination skipped engine stop (scene active)")
            return
        }
        stopEngineIfBackgroundOwned(context: "Continued processing termination")
    }

    private static func continuedProcessingObservation() -> ContinuedProcessingRun.Observation {
        let folders = continuedProcessingFolderSnapshot()
        return ContinuedProcessingRun.Observation(
            engineRunning: SyncBridgeService.isRunning(),
            sceneActive: isSceneActive(),
            folders: folders
        )
    }

    @available(iOS 26.0, *)
    private static func handleContinuedProcessing(task: BGContinuedProcessingTask) async {
        logger.info("Continued processing starting")

        let taskBox = UnsafeSendable(value: task)
        let runLock = OSAllocatedUnfairLock(initialState: ContinuedProcessingRun())

        task.expirationHandler = {
            let effects = runLock.withLock {
                $0.receive(.expired(sceneActive: isSceneActive()))
            }
            guard let completion = continuedProcessingCompletion(in: effects) else { return }
            stopContinuedProcessingEngineIfBackgroundOwned()
            completeContinuedProcessing(completion, task: taskBox.value)
        }

        let initialized = runLock.withLock { run in
            guard !run.isTerminal else { return false }
            taskBox.value.progress.totalUnitCount = 100
            return true
        }
        if !initialized { return }

        await withTaskCancellationHandler {
            while true {
                if Task.isCancelled { return }

                let observation = continuedProcessingObservation()
                var transition = runLock.withLock { run -> (effects: [ContinuedProcessingRun.Effect], terminal: Bool) in
                    let effects = run.receive(.observed(observation))
                    return (effects, run.isTerminal)
                }
                if let completion = continuedProcessingCompletion(in: transition.effects) {
                    completeContinuedProcessing(completion, task: task)
                    return
                }
                if transition.terminal { return }

                if let effect = transition.effects.first,
                   case let .inspectConflicts(token) = effect {
                    await notifyConflictsIfAny()
                    let refreshedObservation = continuedProcessingObservation()
                    transition = runLock.withLock { run in
                        let effects = run.receive(.conflictInspectionFinished(
                            token: token,
                            observation: refreshedObservation
                        ))
                        return (effects, run.isTerminal)
                    }
                    if let completion = continuedProcessingCompletion(in: transition.effects) {
                        completeContinuedProcessing(completion, task: task)
                        return
                    }
                    if transition.terminal { return }
                }

                let pct = averageFolderCompletion()
                let updatedProgress = runLock.withLock { run in
                    guard !run.isTerminal else { return false }
                    taskBox.value.progress.completedUnitCount = Int64(pct)
                    taskBox.value.updateTitle(
                        L10n.tr("Syncing Vault"),
                        subtitle: L10n.fmt("%d%% complete", Int(pct))
                    )
                    return true
                }
                if !updatedProgress { return }

                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    // `onCancel` owns the terminal failure and completion. Once
                    // cancellation wakes this sleep, no later observation may
                    // claim success.
                    return
                }
            }
        } onCancel: {
            let effects = runLock.withLock {
                $0.receive(.cancelled(sceneActive: isSceneActive()))
            }
            guard let completion = continuedProcessingCompletion(in: effects) else { return }
            stopContinuedProcessingEngineIfBackgroundOwned()
            completeContinuedProcessing(completion, task: taskBox.value)
        }
    }

    // MARK: - Helpers

    /// Wait up to `maxWait` for the engine to list a vault and report what
    /// the last read showed (#210); nil when the task was cancelled. Only
    /// an engine that is down after a read ends the wait early — one that
    /// was restarted during the read is read again, as before. The window
    /// keeps its length (#210 did not change it): for a running engine's
    /// empty list it rarely changes the answer — that list is the loaded
    /// configuration, not a start-up gap — but a share accepted in the
    /// foreground meanwhile still counts.
    private static func waitForAnyFolders(maxWait: TimeInterval) async -> FolderAvailability? {
        let deadline = Date(timeIntervalSinceNow: maxWait)
        while Date() < deadline {
            if Task.isCancelled { return nil }
            let read = readFolderAvailability()
            if let end = folderWaitStep(read.availability, engineUpAfterRead: read.engineUpAfterRead) {
                return end
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        if Task.isCancelled { return nil }
        return readFolderAvailability().availability
    }

    /// What one read of the engine's folder list showed (#210). The run's
    /// result stays `.noFoldersConfigured` for every state but `configured`
    /// — a new result value would change the persisted outcome's format —
    /// but its detail and the trace say which it was.
    enum FolderAvailability: Equatable, Sendable {
        /// The engine lists at least one vault.
        case configured
        /// One running engine was up for the read and lists none: nothing
        /// is configured yet, as before a share is accepted. The bridge
        /// loads the configuration before it reports the engine as running
        /// (`StartSyncthing` holds its lock through the load), so this is
        /// no start-up gap.
        case verifiedEmpty
        /// No engine, or not the same one, was up for the whole read: the
        /// empty answer says nothing about the vaults.
        case engineStopped
        /// The engine ran, but its answer could not be read as a list.
        case unreadable

        /// The detail a run that ends here records; nil when it goes on.
        var noVaultsDetail: String? {
            switch self {
            case .configured:
                return nil
            case .verifiedEmpty:
                return L10n.tr("No folders were available for a background run.")
            case .engineStopped:
                return L10n.tr("The sync engine stopped before its vaults could be read.")
            case .unreadable:
                return L10n.tr("The sync engine's vault list could not be read.")
            }
        }
    }

    /// Classify one folder read. Pure, so the matrix is pinned by tests. A
    /// list with vaults counts whatever happened after it: only an engine
    /// that was up returns one. An empty or unreadable answer counts only
    /// if one engine ran across the read — otherwise it is the stopped
    /// bridge's empty answer.
    static func folderAvailability(foldersJSON: String, engineRunningAcrossRead: Bool) -> FolderAvailability {
        guard let data = foldersJSON.data(using: .utf8),
              let folders = try? JSONDecoder().decode([FolderStub].self, from: data) else {
            return engineRunningAcrossRead ? .unreadable : .engineStopped
        }
        if !folders.isEmpty { return .configured }
        return engineRunningAcrossRead ? .verifiedEmpty : .engineStopped
    }

    /// One step of the folder wait (#210): the state that ends the wait, or
    /// nil to read again. A vault ends it; so does an engine that is down
    /// after the read. An engine restarted during the read (a generation
    /// change, classified as stopped) is up afterwards and is read again.
    static func folderWaitStep(_ availability: FolderAvailability, engineUpAfterRead: Bool) -> FolderAvailability? {
        if availability == .configured { return .configured }
        if !engineUpAfterRead { return .engineStopped }
        return nil
    }

    private static func readFolderAvailability() -> (availability: FolderAvailability, engineUpAfterRead: Bool) {
        let generationBefore = SyncBridgeService.eventStreamGeneration()
        let json = SyncBridgeService.getFoldersJSON()
        let generationAfter = SyncBridgeService.eventStreamGeneration()
        return (
            folderAvailability(
                foldersJSON: json,
                engineRunningAcrossRead: generationBefore != 0 && generationBefore == generationAfter
            ),
            generationAfter != 0
        )
    }

    /// Engine cleanup only. The run-owned security-scope token is released by
    /// `withRunOwnedLease` regardless of lifecycle takeover.
    private static func cleanupBackgroundManaged() {
        stopEngineIfBackgroundOwned(context: "Background sync cleanup")
    }

    /// Widget tier for a background completion (#76). Pure so the matrix is
    /// unit-testable. Routes through the SAME header cascade as the
    /// foreground write (decision 012): the run's own result maps to the
    /// severities `backgroundSyncIssueItem` will surface in-app, combined
    /// with the foreground-persisted floor of issues a background run cannot
    /// resolve — so a successful background sync can never overwrite an
    /// honest attention snapshot with a green idle. Engine/vault tiers are
    /// pinned: a stopped bridge is the normal end state of a background-owned
    /// run, not the "Starting" anomaly the foreground tier expresses.
    static func backgroundCompletionWidgetStatus(
        result: SyncResult,
        issueFloor: WidgetSnapshotStore.IssueFloor
    ) -> SyncStatus {
        var severities: [SyncthingManager.SyncIssueSeverity] = []
        switch issueFloor {
        case .none: break
        case .warning: severities.append(.warning)
        case .critical: severities.append(.critical)
        }
        switch result {
        case .synced, .alreadyIdle:
            break
        case .noFoldersConfigured, .notIdleBeforeDeadline:
            severities.append(.warning)
        case .noBookmarkAccess, .bridgeStartFailed, .failed, .settledWithFolderError:
            // settledWithFolderError surfaces in-app via the folderErrors
            // issue (critical), not via backgroundSyncIssueItem — same tier.
            severities.append(.critical)
        }
        return SyncHeaderModel.deriveWidgetStatus(
            hasEngineError: false,
            engineRunning: true,
            issueSeverities: severities,
            hasUnreachableFolders: false,
            isSyncing: false,
            hasSyncFolders: true
        )
    }

    /// Snapshot assembly for a background completion (#76 follow-up). Pure
    /// so the fallback matrix is unit-testable. Two rules keep the widget's
    /// numbers honest when the run cannot supply fresh values:
    /// - The last-sync triple (time, duration, files) is stamped only by a
    ///   successful run; a failure carries the previous snapshot's triple
    ///   forward so "last synced" keeps naming the last real sync, never the
    ///   failure moment.
    /// - The folder count comes from the bridge only while it is readable;
    ///   once a background-owned run stopped it, the bridge reports an empty
    ///   folder list — writing that through rendered "Vaults: 0" on the
    ///   widget, so the previous snapshot's count stands in instead.
    static func backgroundCompletionSnapshot(
        result: SyncResult,
        issueFloor: WidgetSnapshotStore.IssueFloor,
        completedAt: Date,
        startedAt: Date,
        bridgeRunning: Bool,
        liveFolderCount: Int,
        liveSyncedFiles: Int,
        previous: WidgetSnapshotStore.Snapshot?
    ) -> WidgetSnapshotStore.Snapshot {
        let status = backgroundCompletionWidgetStatus(result: result, issueFloor: issueFloor)
        let folderCount = bridgeRunning ? liveFolderCount : (previous?.folderCount ?? 0)
        if result.isSuccessful {
            return WidgetSnapshotStore.Snapshot(
                lastSyncTime: WidgetSnapshotStore.iso8601String(from: completedAt),
                lastSyncDuration: max(0, completedAt.timeIntervalSince(startedAt)),
                status: status.wireValue,
                filesSynced: liveSyncedFiles,
                folderCount: folderCount
            )
        }
        return WidgetSnapshotStore.Snapshot(
            lastSyncTime: previous?.lastSyncTime ?? "",
            lastSyncDuration: previous?.lastSyncDuration ?? 0,
            status: status.wireValue,
            filesSynced: previous?.filesSynced ?? 0,
            folderCount: folderCount
        )
    }

    /// Persist the outcome and the widget snapshot. Call BEFORE
    /// `cleanupBackgroundManaged` — the snapshot reads the folder count and
    /// the synced-file events through the bridge, and cleanup may stop it
    /// (#76 follow-up).
    private static func completeCancelledSync(
        reason: String,
        startedAt: Date,
        initialEventCursor: Int
    ) -> SyncResult {
        trace("Background sync cancelled; releasing run-owned access.")
        return completeSync(
            reason: reason,
            result: .failed,
            detail: SyncResult.failed.issueMessage,
            startedAt: startedAt,
            initialEventCursor: initialEventCursor
        )
    }

    @discardableResult
    private static func completeSync(
        reason: String,
        result: SyncResult,
        detail: String?,
        startedAt: Date,
        initialEventCursor: Int,
        localDataProgressObserved: Bool = false
    ) -> SyncResult {
        let outcome = SyncOutcome(
            timestamp: Date(),
            triggerReason: reason,
            result: result,
            detail: detail,
            localDataProgressObserved: localDataProgressObserved
        )
        persistSyncOutcome(outcome)
        if reason == "silent-push", localDataProgressObserved {
            RelaySyncProofStore.markLocalDataProgressObserved(at: outcome.timestamp)
        }
        WidgetSnapshotStore.write(
            snapshot: backgroundCompletionSnapshot(
                result: result,
                issueFloor: WidgetSnapshotStore.readIssueFloor(),
                completedAt: outcome.timestamp,
                startedAt: startedAt,
                bridgeRunning: SyncBridgeService.isRunning(),
                liveFolderCount: currentFolderCount(),
                liveSyncedFiles: syncedFileCount(since: initialEventCursor),
                previous: WidgetSnapshotStore.read()
            )
        )
        trace("Completed with result=\(result.rawValue).")
        logger.info("Background sync completed (reason=\(reason), result=\(result.rawValue))")
        return result
    }

    private static func persistSyncOutcome(_ outcome: SyncOutcome) {
        guard let data = try? JSONEncoder().encode(outcome) else { return }
        UserDefaults.standard.set(data, forKey: lastSyncOutcomeStorageKey)
        UserDefaults.standard.removeObject(forKey: legacyLastSyncOutcomeStorageKey)
        NotificationCenter.default.post(name: lastSyncOutcomeDidChangeNotification, object: nil)
    }

    /// Settlement classification for one folder, derived purely from its status
    /// fields so it can be unit-tested without the bridge.
    enum FolderSettlement: Equatable, Sendable {
        case idle        // nothing left to do
        case errored     // terminal error — cannot progress without intervention
        case active      // scanning, syncing, or outstanding work to pull
    }

    static func folderSettlement(
        state: String,
        needFiles: Int,
        needBytes: Int64,
        inProgressBytes: Int64
    ) -> FolderSettlement {
        if state == "error" { return .errored }
        // A folder is truly idle only when Syncthing is neither scanning nor
        // syncing AND has no outstanding work. The state field alone is not
        // enough: Syncthing briefly reports `idle` between scan and sync phases
        // while needBytes/needFiles still await a pull. Treating that window as
        // "done" caused background-sync handlers to shut Syncthing down before
        // any file was actually pulled.
        let hasPendingWork = needFiles > 0 || needBytes > 0 || inProgressBytes > 0
        if state == "idle" && !hasPendingWork { return .idle }
        return .active
    }

    /// Per-folder settlement snapshot, or nil when the folder list is empty or a
    /// status fails to decode (can't confirm state — caller treats as not-idle).
    private static func folderSettlements() -> [FolderSettlement]? {
        let json = SyncBridgeService.getFoldersJSON()
        guard let data = json.data(using: .utf8),
              let folders = try? JSONDecoder().decode([FolderStub].self, from: data),
              !folders.isEmpty else {
            return nil
        }

        var settlements: [FolderSettlement] = []
        settlements.reserveCapacity(folders.count)
        for folder in folders {
            let statusJSON = SyncBridgeService.getFolderStatusJSON(folderID: folder.id)
            guard let statusData = statusJSON.data(using: .utf8),
                  let status = try? JSONDecoder().decode(StatusStub.self, from: statusData) else {
                return nil
            }
            settlements.append(folderSettlement(
                state: status.state,
                needFiles: status.needFiles,
                needBytes: status.needBytes,
                inProgressBytes: status.inProgressBytes
            ))
        }
        return settlements
    }

    private static func continuedProcessingFolderSnapshot() -> ContinuedProcessingRun.FolderSnapshot {
        let json = SyncBridgeService.getFoldersJSON()
        guard let data = json.data(using: .utf8),
              let folders = try? JSONDecoder().decode([FolderStub].self, from: data) else {
            return .unreadable
        }

        let expectedFolderIDs = Set(folders.map(\.id))
        var settlements: [String: FolderSettlement] = [:]
        settlements.reserveCapacity(expectedFolderIDs.count)
        for folder in folders {
            let statusJSON = SyncBridgeService.getFolderStatusJSON(folderID: folder.id)
            guard let statusData = statusJSON.data(using: .utf8),
                  let status = try? JSONDecoder().decode(StatusStub.self, from: statusData) else {
                continue
            }
            settlements[folder.id] = folderSettlement(
                state: status.state,
                needFiles: status.needFiles,
                needBytes: status.needBytes,
                inProgressBytes: status.inProgressBytes
            )
        }
        return .readable(folderIDs: expectedFolderIDs, settlements: settlements)
    }

    private static func allFoldersIdle() -> Bool {
        guard let settlements = folderSettlements() else { return false }
        return settlements.allSatisfy { $0 == .idle }
    }

    /// True when no folder can make further progress on its own — every folder
    /// is either idle or in a terminal error state. Used to stop waiting out the
    /// full deadline (and raising a misleading "timed out") when a folder is
    /// stuck in error and nothing more can happen.
    private static func allFoldersSettledOrErrored() -> Bool {
        guard let settlements = folderSettlements() else { return false }
        return settlements.allSatisfy { $0 != .active }
    }

    private static func averageFolderCompletion() -> Double {
        let json = SyncBridgeService.getFoldersJSON()
        guard let data = json.data(using: .utf8),
              let folders = try? JSONDecoder().decode([FolderStub].self, from: data),
              !folders.isEmpty else {
            return 0
        }

        var total: Double = 0
        for folder in folders {
            let statusJSON = SyncBridgeService.getFolderStatusJSON(folderID: folder.id)
            if let d = statusJSON.data(using: .utf8),
               let s = try? JSONDecoder().decode(StatusStub.self, from: d) {
                total += s.completionPct
            }
            // Decode failure contributes 0%, not 100%
        }
        return total / Double(folders.count)
    }

    private static func currentFolderCount() -> Int {
        let json = SyncBridgeService.getFoldersJSON()
        guard let data = json.data(using: .utf8),
              let folders = try? JSONDecoder().decode([FolderStub].self, from: data) else {
            return 0
        }
        return folders.count
    }

    private static func syncedFileCount(since lastEventID: Int) -> Int {
        let events = decodeBridgeEvents(from: SyncBridgeService.getEventsSince(lastID: lastEventID))
        return events.reduce(into: 0) { count, event in
            guard event.type == "ItemFinished" else { return }
            let error = event.data?["error"] ?? ""
            if error.isEmpty {
                count += 1
            }
        }
    }

    private static func notifyConflictsIfAny() async {
        // If the app is foreground-active, the in-app conflict UI already
        // surfaces these — don't also post a banner, and don't race the
        // foreground poll's baseline reconcile over the shared count key. (A
        // silent push can arrive while the app is open.)
        guard !isSceneActive() else { return }

        // In-app toggle (default ON). Read the raw object so an absent key —
        // every install from before this feature shipped — reads as ON, not
        // false (UserDefaults.bool returns false for a missing key). Gating
        // here, before the per-folder conflict scan, also skips that disk I/O
        // when the user has turned banners off.
        let bannersEnabled = (UserDefaults.standard.object(forKey: conflictNotificationsEnabledKey) as? Bool) ?? true
        guard bannersEnabled else { return }

        guard let count = currentConflictCount() else {
            // Unreadable conflict snapshot (transient bridge/decode failure) —
            // leave the banner and persisted baseline untouched rather than
            // mistaking it for "no conflicts".
            return
        }
        let lastCount = UserDefaults.standard.integer(forKey: lastNotifiedConflictCountKey)
        let action = conflictNotificationAction(currentCount: count, lastNotifiedCount: lastCount)

        switch action {
        case .suppress:
            // Same count as last time — not new information. Leave the existing
            // banner alone so the screen does not light up every silent push.
            return

        case .clear:
            UNUserNotificationCenter.current().removeDeliveredNotifications(
                withIdentifiers: [conflictNotificationIdentifier]
            )
            UserDefaults.standard.set(0, forKey: lastNotifiedConflictCountKey)
            return

        case .alert, .updateQuiet:
            let content = UNMutableNotificationContent()
            content.title = L10n.tr("Sync Conflicts")
            content.body = count == 1
                ? L10n.tr("1 file has a sync conflict. Open VaultSync to resolve it.")
                : L10n.fmt("%d files have sync conflicts. Open VaultSync to resolve them.", count)
            if action == .alert {
                content.sound = .default
                content.interruptionLevel = .active
            } else {
                // Count dropped (some resolved) — refresh the number without a
                // sound or screen-wake.
                content.interruptionLevel = .passive
            }

            let request = UNNotificationRequest(
                identifier: conflictNotificationIdentifier,
                content: content,
                trigger: nil
            )

            do {
                try await UNUserNotificationCenter.current().add(request)
                UserDefaults.standard.set(count, forKey: lastNotifiedConflictCountKey)
                logger.info("Conflict notification \(action == .alert ? "posted" : "updated quietly") (\(count) conflicts)")
            } catch {
                logger.error("Failed to send notification")
            }
        }
    }

    /// Distinct conflicted files across all folders, as reported by the
    /// bridge's on-disk scan. Counts files (not copies) — same semantics as
    /// `SyncthingManager.unresolvedConflictCount` and the in-app banner, and
    /// the notification copy says "N files have sync conflicts".
    ///
    /// Returns nil when the snapshot is UNREADABLE — the folder list or any
    /// folder's conflict list failed to decode. A transient bridge/decode
    /// failure must NOT be mistaken for "no conflicts": that would clear the
    /// banner and reset the baseline, and the next successful read would then
    /// re-alert the still-present conflicts as if they were new.
    private static func currentConflictCount() -> Int? {
        let json = SyncBridgeService.getFoldersJSON()
        guard let data = json.data(using: .utf8),
              let folders = try? JSONDecoder().decode([FolderStub].self, from: data) else {
            return nil
        }

        var count = 0
        for folder in folders {
            let cJSON = SyncBridgeService.getConflictFilesJSON(folderID: folder.id)
            guard let cData = cJSON.data(using: .utf8),
                  let conflicts = try? JSONDecoder().decode([ConflictStub].self, from: cData) else {
                // Suppress rather than undercount this folder's conflicts to 0.
                return nil
            }
            count += Set(conflicts.map(\.originalPath)).count
        }
        return count
    }

    private static func restoreBookmarkAccess(
        owner: SecurityScopedLeaseOwner
    ) -> SecurityScopedLease? {
        let id = "obsidian-root"
        guard let resolvedBookmark = BookmarkService.resolveBookmark(identifier: id) else {
            trace("Bookmark lookup returned no stored Obsidian root.")
            return nil
        }
        let url = resolvedBookmark.url
        guard let lease = BookmarkService.acquireAccess(to: url, owner: owner) else {
            trace("Bookmark access start failed.")
            return nil
        }
        if resolvedBookmark.isStale {
            let refreshedData: Data
            do {
                refreshedData = try BookmarkService.makeBookmarkData(for: url)
            } catch {
                logger.warning("Could not refresh stale Obsidian bookmark")
                trace("Failed to refresh stale bookmark during background sync.")
                lease.release()
                return nil
            }
            guard BookmarkService.refreshBookmarkData(
                refreshedData,
                replacing: resolvedBookmark.sourceData,
                identifier: id
            ) else {
                trace("Skipped stale bookmark refresh after a concurrent permission change.")
                lease.release()
                return nil
            }
            logger.info("Refreshed stale Obsidian bookmark in background")
            trace("Refreshed stale bookmark during background sync.")
        }
        return lease
    }

    private static func syncthingConfigDir() -> String {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("syncthing", isDirectory: true).path
    }

    /// Rescans every folder, each on its own, and waits for all (#635).
    private static func requestFolderRescans() async -> Int? {
        guard let folderIDs = configuredFolderIDs() else { return nil }
        _ = await FolderRescans.shared.rescan(folderIDs)
        return folderIDs.count
    }

    /// Asks for a rescan of every folder and returns at once (#635).
    private static func askFolderRescans() {
        configuredFolderIDs()?.forEach(FolderRescans.shared.request)
    }

    private static func configuredFolderIDs() -> [String]? {
        let json = SyncBridgeService.getFoldersJSON()
        guard let data = json.data(using: .utf8),
              let folders = try? JSONDecoder().decode([FolderStub].self, from: data) else {
            return nil
        }
        return folders.map(\.id)
    }

    private static func waitForSilentPushWakeEvidence(maxWait: TimeInterval) async -> Bool {
        let deadline = Date(timeIntervalSinceNow: maxWait)
        while Date() < deadline {
            if Task.isCancelled { return false }
            let hasPeer = hasAnyConnectedPeer()
            let idle = allFoldersIdle()
            if hasPeer || !idle {
                trace("Wake evidence observed: connectedPeer=\(hasPeer), allFoldersIdle=\(idle).")
                return true
            }
            if !SyncBridgeService.isRunning() {
                trace("Wake evidence check aborted because bridge stopped running.")
                return false
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        if Task.isCancelled { return false }
        let hasPeer = hasAnyConnectedPeer()
        let idle = allFoldersIdle()
        trace("Wake evidence window ended: connectedPeer=\(hasPeer), allFoldersIdle=\(idle).")
        return hasPeer || !idle
    }

    private static func hasAnyConnectedPeer() -> Bool {
        let json = SyncBridgeService.getDevicesJSON()
        guard let data = json.data(using: .utf8),
              let devices = try? JSONDecoder().decode([DeviceStub].self, from: data) else {
            return false
        }
        return devices.contains { $0.connected && !$0.paused }
    }

    enum ForcedRestartOutcome: Equatable, Sendable {
        case restarted
        /// The foreground claimed the lifecycle before the stop claim landed:
        /// the running engine is the foreground's now, nothing was stopped.
        case foregroundOwns
        case failed(detail: String?)
    }

    private static func forceRestartForSilentPush() async -> ForcedRestartOutcome {
        // One claim across stop, settle and start (#183): a foreground start
        // or adoption cannot slip in between the two halves, so the
        // restarted engine has exactly one owner — this run.
        let run = await withBackgroundStopClaim(context: "Forced silent-push restart") { () -> ForcedRestartOutcome in
            if SyncBridgeService.isRunning() {
                trace("Forced restart stopping running bridge first.")
                if let stopError = SyncBridgeService.stopSyncthing() {
                    logger.warning("Forced silent-push restart — engine stop overran its deadline: \(stopError, privacy: .public)")
                }
                try? await Task.sleep(for: .milliseconds(350))
                if Task.isCancelled {
                    return .failed(detail: SyncResult.failed.issueMessage)
                }
            }
            return startBridgeForForcedRestart()
        }
        switch run {
        case .ran(let outcome):
            return outcome
        case .foregroundOwns:
            return .foregroundOwns
        case .alreadyStopping:
            // Only this leader's own expiration handler can hold the other
            // claim: the run is being cancelled, nothing restarts.
            return .failed(detail: SyncResult.failed.issueMessage)
        }
    }

    private static func startBridgeForForcedRestart() -> ForcedRestartOutcome {
        let configDir = syncthingConfigDir()
        let err = SyncBridgeService.startSyncthing(configDir: configDir)
        if let err, !err.isEmpty, !SyncBridgeService.isRunning() {
            trace("Forced restart start failed.")
            return .failed(detail: L10n.tr("The embedded sync engine could not restart."))
        }
        trace("Forced restart started bridge successfully.")
        return .restarted
    }

    private static func traceFolderStatuses(label: String) {
        let json = SyncBridgeService.getFoldersJSON()
        guard let data = json.data(using: .utf8),
              let folders = try? JSONDecoder().decode([FolderStub].self, from: data),
              !folders.isEmpty else {
            trace("Folder status [\(label)]: no decodable folders.")
            return
        }

        var idleCount = 0
        var activeCount = 0
        var errorCount = 0
        var decodeFailureCount = 0
        var foldersWithPendingWork = 0
        for folder in folders {
            guard let status = SyncBridgeService.getFolderStatus(folderID: folder.id) else {
                decodeFailureCount += 1
                continue
            }
            switch folderSettlement(
                state: status.state,
                needFiles: status.needFiles,
                needBytes: status.needBytes,
                inProgressBytes: status.inProgressBytes
            ) {
            case .idle: idleCount += 1
            case .active: activeCount += 1
            case .errored: errorCount += 1
            }
            if status.needFiles > 0 || status.needBytes > 0 || status.inProgressBytes > 0 {
                foldersWithPendingWork += 1
            }
        }
        trace(
            "Folder status [\(label)]: count=\(folders.count), idle=\(idleCount), active=\(activeCount), errors=\(errorCount), pending=\(foldersWithPendingWork), unreadable=\(decodeFailureCount)."
        )
    }

    private static func traceRelevantBridgeEvents(since lastEventID: inout Int, label: String) {
        let events = decodeBridgeEvents(from: SyncBridgeService.getEventsSince(lastID: lastEventID))
        if let lastSeen = events.last?.id, lastSeen > lastEventID {
            lastEventID = lastSeen
        }

        let relevant = events.filter(\.isDiagnosticRelevant)
        guard !relevant.isEmpty else {
            trace("Bridge events [\(label)]: none since cursor.")
            return
        }

        let typeCounts = relevant.reduce(into: [String: Int]()) { counts, event in
            let category: String
            switch event.type {
            case "DeviceConnected", "DeviceDisconnected": category = "connection"
            case "LocalIndexUpdated", "RemoteIndexUpdated": category = "index"
            case "ItemStarted", "ItemFinished": category = "item"
            case "StateChanged": category = "state"
            case "FolderCompletion": category = "completion"
            case "FolderErrors": category = "error"
            default: category = "other"
            }
            counts[category, default: 0] += 1
        }
        let summary = typeCounts.keys.sorted().map { "\($0)=\(typeCounts[$0, default: 0])" }.joined(separator: ", ")
        trace("Bridge events [\(label)]: count=\(relevant.count), \(summary).")
    }

    private static func trace(_ message: String) {
        logger.debug("\(message, privacy: .public)")
    }

    private static func latestBridgeEventID() -> Int {
        let snapshot = decodeBridgeEvents(from: SyncBridgeService.getEventsSince(lastID: 0))
        return snapshot.last?.id ?? 0
    }

    private static func decodeBridgeEvents(from json: String) -> [BridgeEventStub] {
        guard let data = json.data(using: .utf8),
              let events = try? JSONDecoder().decode([BridgeEventStub].self, from: data) else {
            return []
        }
        return events
    }

    private static func progressTrackerTraceIfNeeded(_ snapshot: SilentPushProgressTracker.ProgressSnapshot) {
        guard let summary = snapshot.summaryForTrace else { return }
        trace(summary)
    }

    // MARK: - Stub types for JSON decoding

    private struct FolderStub: Decodable {
        let id: String
    }

    private struct DeviceStub: Decodable {
        let connected: Bool
        let paused: Bool

        private enum CodingKeys: String, CodingKey {
            case connected
            case paused
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            connected = try container.decode(Bool.self, forKey: .connected)
            paused = try container.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        }
    }

    private struct StatusStub: Decodable {
        let state: String
        let completionPct: Double
        let needFiles: Int
        let needBytes: Int64
        let inProgressBytes: Int64
    }

    private struct ConflictStub: Decodable {
        let originalPath: String
        let conflictPath: String
    }

    struct SilentPushProgressTracker: Sendable {
        struct ProgressSnapshot: Sendable {
            let lastEventID: Int
            let requiresLocalDataProgress: Bool
            let sawLocalDataProgress: Bool
            let summaryForTrace: String?
        }

        var lastEventID: Int
        let startedAt: Date
        var requiresLocalDataProgress = false
        private(set) var sawLocalDataProgress = false

        mutating func poll() -> ProgressSnapshot {
            let events = BackgroundSyncService.decodeBridgeEvents(
                from: SyncBridgeService.getEventsSince(lastID: lastEventID)
            )
            return observe(events)
        }

        mutating func observe(_ events: [BridgeEventStub]) -> ProgressSnapshot {
            var summary: String?
            for event in events {
                guard event.id > lastEventID else { continue }
                lastEventID = event.id
                if !sawLocalDataProgress && event.indicatesLocalDataProgress(since: startedAt) {
                    sawLocalDataProgress = true
                    requiresLocalDataProgress = false
                    summary = "Observed local data progress."
                }
            }

            return ProgressSnapshot(
                lastEventID: lastEventID,
                requiresLocalDataProgress: requiresLocalDataProgress,
                sawLocalDataProgress: sawLocalDataProgress,
                summaryForTrace: summary
            )
        }
    }

    struct BridgeEventStub: Decodable, Sendable {
        let id: Int
        let type: String
        let time: String
        let data: [String: String]?

        var isDiagnosticRelevant: Bool {
            switch type {
            case "DeviceConnected", "DeviceDisconnected", "LocalIndexUpdated", "RemoteIndexUpdated",
                 "ItemStarted", "ItemFinished", "StateChanged", "FolderCompletion", "FolderErrors":
                return true
            default:
                return false
            }
        }

        func indicatesLocalDataProgress(since startedAt: Date) -> Bool {
            guard type == "ItemFinished",
                  data?["type"] == "file",
                  data?["action"] == "update" || data?["action"] == "delete",
                  (data?["error"] ?? "").isEmpty,
                  data?["folder"]?.isEmpty == false,
                  let eventDate = SyncBridgeService.parseBridgeTimestamp(time),
                  eventDate >= startedAt else {
                return false
            }
            return true
        }
    }
}
