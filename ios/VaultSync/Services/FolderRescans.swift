import Foundation
import os

/// Rescans of Syncthing's folders, each folder on its own (#635): a bridge
/// rescan returns only when its scan ends, and a pulling folder scans after
/// its pull. Per folder one rescan runs and at most one more waits for it.
final class FolderRescans: Sendable {
    struct Environment: Sendable {
        /// Blocks until the folder's scan ends; nil, or the bridge's refusal.
        var rescan: @Sendable (String) -> String?

        static let live = Environment(rescan: { SyncBridgeService.rescanFolder(folderID: $0) })
    }

    static let shared = FolderRescans(environment: .live)

    /// The bridge's own answer while no Syncthing runs.
    static let stoppedAnswer = "syncthing not running"

    private struct Folder: Sendable {
        /// Waiting for the answer of the rescan that runs.
        var running: [CheckedContinuation<String?, Never>]
        /// nil while no rescan waits; else who waits for its answer.
        var next: [CheckedContinuation<String?, Never>]?
    }

    private struct State: Sendable {
        /// Raised at each stop or start of Syncthing; an older run answers no one.
        var generation = 0
        var folders: [String: Folder] = [:]
    }

    private let environment: Environment
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(environment: Environment) {
        self.environment = environment
    }

    /// Asks for a rescan of `folderID` and returns at once.
    func request(_ folderID: String) {
        enqueue(folderID, waiter: nil)
    }

    /// Asks for a rescan of `folderID` and returns the answer of the rescan
    /// that starts after this request.
    func rescan(_ folderID: String) async -> String? {
        await withCheckedContinuation { enqueue(folderID, waiter: $0) }
    }

    /// Rescans the folders side by side; the answers in the order asked.
    func rescan(_ folderIDs: [String]) async -> [(folderID: String, answer: String?)] {
        let answers = await withTaskGroup(of: (String, String?).self) { group -> [String: String?] in
            for id in Set(folderIDs) {
                group.addTask { (id, await self.rescan(id)) }
            }
            var answers: [String: String?] = [:]
            for await (id, answer) in group {
                answers[id] = answer
            }
            return answers
        }
        return folderIDs.map { ($0, answers[$0] ?? nil) }
    }

    /// Syncthing stopped or starts again: a rescan under way may never return,
    /// as for a folder stopped before its first scan, so every entry is dropped
    /// and its waiters answered now; a late answer changes nothing (#635).
    func engineStopped() {
        let waiters = state.withLock { state -> [CheckedContinuation<String?, Never>] in
            let waiters = state.folders.values.flatMap { $0.running + ($0.next ?? []) }
            state.generation += 1
            state.folders = [:]
            return waiters
        }
        waiters.forEach { $0.resume(returning: Self.stoppedAnswer) }
    }

    private func enqueue(_ folderID: String, waiter: CheckedContinuation<String?, Never>?) {
        let starts = state.withLock { state -> Int? in
            guard var folder = state.folders[folderID] else {
                state.folders[folderID] = Folder(running: waiter.map { [$0] } ?? [], next: nil)
                return state.generation
            }
            folder.next = (folder.next ?? []) + (waiter.map { [$0] } ?? [])
            state.folders[folderID] = folder
            return nil
        }
        // A thread of its own: the call blocks, and Swift's pool has a thread per core.
        if let generation = starts {
            DispatchQueue.global(qos: .userInitiated).async { self.run(folderID, generation: generation) }
        }
    }

    private func run(_ folderID: String, generation: Int) {
        while true {
            let answer = environment.rescan(folderID)
            let (answered, again) = state.withLock { state -> ([CheckedContinuation<String?, Never>], Bool) in
                guard state.generation == generation, let folder = state.folders[folderID] else { return ([], false) }
                if let next = folder.next {
                    state.folders[folderID] = Folder(running: next, next: nil)
                    return (folder.running, true)
                }
                state.folders[folderID] = nil
                return (folder.running, false)
            }
            answered.forEach { $0.resume(returning: answer) }
            if !again { return }
        }
    }
}
