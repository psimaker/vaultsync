import Foundation
import os

/// The lifecycle guards of `BackgroundSyncService.performBackgroundSync`,
/// extracted behind injectable seams so their exact read-timing is
/// unit-pinnable without a running engine (#61).
///
/// Why timing matters more than the boolean logic here: the forced-restart
/// guard re-reads the foreground lifecycle lock AT DECISION TIME. A snapshot
/// from cycle start goes stale exactly when the user opens the app mid-push
/// and the foreground adopts the running engine (#60) — restarting on the
/// stale value would stop the engine right under the adopted foreground
/// manager. That re-read is the invariant these seams pin.
struct BackgroundSyncGuards {

    /// Process-global reads the guards depend on. Production uses `.live`;
    /// tests inject closures and count/flip them mid-cycle.
    struct Environment {
        /// One blocking bridge call: is the embedded engine running?
        var bridgeRunning: () -> Bool
        /// Does the foreground scene currently own the engine lifecycle?
        var foregroundOwnsLifecycle: () -> Bool
    }

    let environment: Environment

    /// The single bridge read at cycle start. Both consumers — the
    /// silent-push fast path and the ownership decision — must judge the
    /// SAME snapshot: a second read could see a different engine state and
    /// let the cycle both rescan-as-running and start-as-stopped.
    func bridgeSnapshot() -> Bool {
        environment.bridgeRunning()
    }

    /// Syncthing runs no filesystem watcher on iOS (#635): a run that finds it
    /// running rescans every folder, so edits made since its last scan go out
    /// now, whatever woke the app. For a silent push the rescan also wakes Go's
    /// dialer after iOS tore down the peer sockets. A start scans by itself.
    static func shouldRescanAtStart(bridgeAlreadyRunning: Bool) -> Bool {
        bridgeAlreadyRunning
    }

    enum RescanOutcome: Equatable, Sendable {
        /// Every folder's rescan returned; the number of folders asked.
        case finished(folders: Int)
        /// The folder list could not be read, so nothing was rescanned.
        case folderListUnreadable
        /// The deadline or a cancellation came first; the scans go on.
        case stillScanning
    }

    /// Runs `rescanAll` off the caller's task and waits for it until
    /// `deadline` at most: a bridge rescan returns only when its scan ends,
    /// which for a large vault can outlast a background run's time (#635).
    static func rescan(
        until deadline: Date,
        _ rescanAll: @escaping @Sendable () -> Int?
    ) async -> RescanOutcome {
        let outcome = OSAllocatedUnfairLock<RescanOutcome?>(initialState: nil)
        Task.detached(priority: .userInitiated) {
            let finished = rescanAll().map(RescanOutcome.finished(folders:)) ?? .folderListUnreadable
            outcome.withLock { $0 = finished }
        }
        while Date() < deadline, !Task.isCancelled {
            if let finished = outcome.withLock({ $0 }) { return finished }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return outcome.withLock { $0 } ?? .stillScanning
    }

    struct LifecycleOwnership {
        /// The lock value the decision was based on — callers trace it.
        let foregroundOwns: Bool
        /// True when this background cycle must start (and later stop) the
        /// engine itself.
        let backgroundOwns: Bool
    }

    /// Reads the lifecycle lock exactly once. Background owns the engine only
    /// when nobody else does: not a still-running engine (a previous owner's),
    /// not a foreground scene holding the claim.
    func lifecycleOwnership(bridgeAlreadyRunning: Bool) -> LifecycleOwnership {
        let foregroundOwns = environment.foregroundOwnsLifecycle()
        return LifecycleOwnership(
            foregroundOwns: foregroundOwns,
            backgroundOwns: !bridgeAlreadyRunning && !foregroundOwns
        )
    }

    /// The forced-restart guard for a silent push that showed no wake
    /// evidence. Re-reads the lock at decision time — NEVER a cycle-start
    /// snapshot; see the type comment for the #60 race this closes. The
    /// expiration handlers re-read the same way.
    func shouldForceRestartForSilentPush(sawWakeEvidence: Bool) -> Bool {
        !sawWakeEvidence && !environment.foregroundOwnsLifecycle()
    }
}

extension BackgroundSyncGuards.Environment {
    /// Computed, not stored: a closure struct in a shared `static let` is not
    /// concurrency-safe under Swift 6 — each sync cycle gets a fresh value.
    static var live: Self {
        Self(
            bridgeRunning: { SyncBridgeService.isRunning() },
            foregroundOwnsLifecycle: {
                BackgroundSyncService.lifecycleLock.withLock { $0.foregroundActive }
            }
        )
    }
}
