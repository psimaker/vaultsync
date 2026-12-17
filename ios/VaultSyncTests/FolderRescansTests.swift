import Foundation
import os
import Testing
@testable import VaultSync

/// Each vault's rescan runs on its own, and per vault one rescan runs with at
/// most one more waiting (#635). The bridge's blocking call is a closure here.
@Suite("Folder rescans run per vault and coalesce (#635)")
struct FolderRescansTests {
    /// Counts each folder's rescans; the first one of a folder in `blocked`
    /// waits for `release`. Each answer names its rescan's number.
    final class Bridge: Sendable {
        let calls = OSAllocatedUnfairLock(initialState: [String: Int]())
        let release = DispatchSemaphore(value: 0)
        let blocked: Set<String>

        init(blocked: Set<String>) {
            self.blocked = blocked
        }

        func count(_ folderID: String) -> Int {
            calls.withLock { $0[folderID, default: 0] }
        }

        var environment: FolderRescans.Environment {
            .init(rescan: { [self] folderID in
                let call = calls.withLock { calls -> Int in
                    calls[folderID, default: 0] += 1
                    return calls[folderID, default: 0]
                }
                if call == 1, blocked.contains(folderID) {
                    _ = release.wait(timeout: .now() + 30)
                }
                return "answer \(call)"
            })
        }
    }

    private func waitUntil(seconds: Double = 10, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    @Test("A vault whose rescan blocks does not hold back another's (#635)")
    func aBlockedVaultHoldsBackNoOther() async {
        let bridge = Bridge(blocked: ["pulling"])
        let rescans = FolderRescans(environment: bridge.environment)
        defer { bridge.release.signal() }

        async let both = rescans.rescan(["pulling", "edited"])
        #expect(await waitUntil { bridge.count("pulling") == 1 && bridge.count("edited") == 1 })
        let started = ContinuousClock.now
        let edited = await rescans.rescan("edited")
        #expect(edited == "answer 2")
        #expect(ContinuousClock.now - started < .seconds(5), "the edited vault waited for the pulling one")
        #expect(bridge.count("pulling") == 1)

        bridge.release.signal()
        let answers = await both
        #expect(answers.map(\.folderID) == ["pulling", "edited"])
        #expect(answers.map(\.answer) == ["answer 1", "answer 1"])
    }

    @Test("Ten requests during one blocked rescan lead to exactly one more (#635)")
    func tenRequestsLeadToOneMore() async {
        let bridge = Bridge(blocked: ["vault"])
        let rescans = FolderRescans(environment: bridge.environment)
        defer { bridge.release.signal() }

        rescans.request("vault")
        #expect(await waitUntil { bridge.count("vault") == 1 })
        for _ in 0..<10 {
            rescans.request("vault")
        }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(bridge.count("vault") == 1, "a request started a rescan beside the running one")

        bridge.release.signal()
        #expect(await waitUntil { bridge.count("vault") == 2 })
        try? await Task.sleep(for: .milliseconds(300))
        #expect(bridge.count("vault") == 2, "the waiting requests ran more than one rescan")

        // Nothing runs now, so the next request starts a rescan of its own.
        #expect(await rescans.rescan("vault") == "answer 3")
    }

    @Test("A rescan that never returns, then a stop: the next request runs, and the late answer changes nothing (#635)")
    func aStopDropsARescanThatNeverReturns() async {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let first = DispatchSemaphore(value: 0)
        let second = DispatchSemaphore(value: 0)
        // The first rescan returns only when the test lets it, as one of a folder
        // stopped before its first scan never does; the second waits for that.
        let rescans = FolderRescans(environment: .init(rescan: { _ in
            let call = calls.withLock { $0 += 1; return $0 }
            if call <= 2 { _ = (call == 1 ? first : second).wait(timeout: .now() + 30) }
            return "answer \(call)"
        }))
        let answers = OSAllocatedUnfairLock(initialState: [String: String]())
        let ask: @Sendable (String) -> Void = { name in
            Task {
                let answer = await rescans.rescan("vault")
                answers.withLock { $0[name] = answer ?? "none" }
            }
        }
        defer {
            first.signal()
            second.signal()
        }

        ask("stranded")
        #expect(await waitUntil { calls.withLock { $0 } == 1 })
        rescans.engineStopped()
        #expect(await waitUntil(seconds: 5) { answers.withLock { $0["stranded"] } == FolderRescans.stoppedAnswer })

        ask("after the stop")
        #expect(await waitUntil(seconds: 5) { calls.withLock { $0 } == 2 }, "the request after the stop waited for the stranded rescan")
        first.signal()
        try? await Task.sleep(for: .milliseconds(200))
        second.signal()
        #expect(await waitUntil(seconds: 5) { answers.withLock { $0["after the stop"] } != nil })
        #expect(answers.withLock { $0["after the stop"] } == "answer 2", "the late answer reached the request after the stop")
    }
}
