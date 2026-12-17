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

    private struct Folder: Sendable {
        /// Waiting for the answer of the rescan that runs.
        var running: [CheckedContinuation<String?, Never>]
        /// nil while no rescan waits; else who waits for its answer.
        var next: [CheckedContinuation<String?, Never>]?
    }

    private let environment: Environment
    private let folders = OSAllocatedUnfairLock(initialState: [String: Folder]())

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

    private func enqueue(_ folderID: String, waiter: CheckedContinuation<String?, Never>?) {
        let starts = folders.withLock { folders -> Bool in
            guard var folder = folders[folderID] else {
                folders[folderID] = Folder(running: waiter.map { [$0] } ?? [], next: nil)
                return true
            }
            folder.next = (folder.next ?? []) + (waiter.map { [$0] } ?? [])
            folders[folderID] = folder
            return false
        }
        // A thread of its own: the call blocks, and Swift's pool has a thread per core.
        if starts {
            DispatchQueue.global(qos: .userInitiated).async { self.run(folderID) }
        }
    }

    private func run(_ folderID: String) {
        while true {
            let answer = environment.rescan(folderID)
            let (answered, again) = folders.withLock { folders -> ([CheckedContinuation<String?, Never>], Bool) in
                guard let folder = folders[folderID] else { return ([], false) }
                if let next = folder.next {
                    folders[folderID] = Folder(running: next, next: nil)
                    return (folder.running, true)
                }
                folders[folderID] = nil
                return (folder.running, false)
            }
            answered.forEach { $0.resume(returning: answer) }
            if !again { return }
        }
    }
}
