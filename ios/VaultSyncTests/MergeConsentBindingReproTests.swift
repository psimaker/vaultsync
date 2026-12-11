import Foundation
import Testing
@testable import VaultSync

/// The yes to the merge question is given for the folder the question named
/// (decision 007, safety rule 7). Reproduction: the accept places the share
/// again when the yes arrives, and the yes opens whatever folder that
/// placement names at that moment.
@Suite("The merge confirmation holds only for the folder the question named")
struct MergeConsentBindingReproTests {

    private let identity: (String) -> String = { $0 }

    private func decide(
        name: String,
        occupied: Set<String> = [],
        mergeConfirmed: Bool,
        listings: [String: [String]]
    ) -> ShareTargetDecision {
        VaultManager.resolveAcceptPath(
            manualTarget: nil,
            manualTargetConsented: false,
            rawRoot: "/Obsidian",
            rootIsVault: false,
            folderName: name,
            occupiedCanonLower: Set(occupied.map { $0.lowercased() }),
            mergeConfirmed: mergeConfirmed,
            canonicalize: identity,
            listingFor: { listings[$0] }
        )
    }

    @Test("A yes for \"Notes\" does not combine the share with \"Notes (2)\" once another vault took \"Notes\"")
    func aYesForNotesDoesNotOpenTheNumberedFolder() {
        let listings = ["/Obsidian/Notes": ["a.md"], "/Obsidian/Notes (2)": ["b.md"]]
        let asked = decide(name: "Notes", mergeConfirmed: false, listings: listings)
        #expect(asked == .requiresMergeConfirmation(path: "/Obsidian/Notes", targetName: "Notes"))

        // While the question is open, another vault starts syncing in "Notes".
        let afterTheYes = decide(name: "Notes", occupied: ["/Obsidian/Notes"], mergeConfirmed: true, listings: listings)
        #expect(
            afterTheYes != .path("/Obsidian/Notes (2)"),
            "the yes for \"Notes\" combines the share with \"Notes (2)\", which holds files nobody was asked about"
        )
    }

    @Test("A yes for the rule's folder name does not follow the share to a folder under its earlier name that appeared meanwhile (#320)")
    func aYesDoesNotFollowTheEarlierName() {
        let ruleName = "Notes"
        let earlierName = "No" + String(Unicode.Scalar(0x200B as UInt32)!) + "tes"
        let earlier = "/Obsidian/" + earlierName
        var onDisk: Set<String> = ["/Obsidian/Notes"]
        var listings = ["/Obsidian/Notes": ["a.md"]]
        func folderName() -> String {
            VaultManager.placedShareFolderName(
                ruleName: ruleName,
                earlierName: earlierName,
                rawRoot: "/Obsidian",
                occupiedCanonLower: [],
                canonicalize: identity,
                directoryExists: { onDisk.contains($0) }
            )
        }

        let asked = decide(name: folderName(), mergeConfirmed: false, listings: listings)
        #expect(asked == .requiresMergeConfirmation(path: "/Obsidian/Notes", targetName: "Notes"))

        // While the question is open, a folder under the earlier name appears,
        // with a note in it.
        onDisk.insert(earlier)
        listings[earlier] = ["c.md"]
        let afterTheYes = decide(name: folderName(), mergeConfirmed: true, listings: listings)
        #expect(
            afterTheYes != .path(earlier),
            "the yes for \"Notes\" combines the share with the folder under its earlier name, which the question never named"
        )
    }
}

extension EngineBridgeSuites {
    /// The same through the live accept and the bridge: asked about "Notes",
    /// the share is accepted into another folder that holds files.
    @Suite("A real yes combines the share with the folder the question named, and no other")
    struct MergeConsentBindingThroughTheBridgeReproTests {

        private struct BridgeFolder: Decodable {
            let id: String
            let path: String
        }

        private func configured(_ folderID: String) -> BridgeFolder? {
            let data = Data(SyncBridgeService.getFoldersJSON().utf8)
            let folders = (try? JSONDecoder().decode([BridgeFolder].self, from: data)) ?? []
            return folders.first { $0.id == folderID }
        }

        @MainActor
        @Test("A yes given for \"Notes\" does not accept the share into a \"Notes (2)\" that holds files")
        func theYesStaysWithTheNamedFolder() async throws {
            TestSupport.resetSyncthingState()
            BackgroundSyncService.lifecycleLock.withLock { $0.releaseForeground() }
            #expect(SyncBridgeService.startSyncthing(configDir: TestSupport.syncthingConfigPath()) == nil)

            let syncthingManager = SyncthingManager()
            #expect(syncthingManager.adoptRunningEngine())

            let asking = "consent-\(UUID().uuidString)"
            let other = "consent-\(UUID().uuidString)"
            let sandbox = FileManager.default.temporaryDirectory
                .appendingPathComponent("consent-binding-\(UUID().uuidString)", isDirectory: true)
            defer {
                syncthingManager.stop()
                TestSupport.resetSyncthingState()
                FolderPathReconciler.removeRel(forFolder: asking)
                FolderPathReconciler.removeRel(forFolder: other)
                try? FileManager.default.removeItem(at: sandbox)
            }

            let root = sandbox
                .appendingPathComponent("Containers/Data/Application/\(UUID().uuidString)/Documents", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let vaultManager = VaultManager()
            vaultManager._testSetAccess(accessible: true, detectedVaults: [], obsidianDirectoryURL: root)

            // "Notes" holds a note: the question names it.
            let notes = root.appendingPathComponent("Notes", isDirectory: true)
            try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: false)
            try Data("# Mine\n".utf8).write(to: notes.appendingPathComponent("mine.md"))
            let share = SyncthingManager.PendingFolderInfo(id: asking, label: "Notes", offeredBy: [])
            let asked = vaultManager.acceptPendingShare(folder: share, syncthingManager: syncthingManager, mergeConfirmed: false)
            #expect(asked == .needsMergeConfirmation(targetName: "Notes"))

            // While the question is open, another vault starts syncing in
            // "Notes", and a "Notes (2)" with someone else's note is there.
            let otherShare = SyncthingManager.PendingFolderInfo(id: other, label: "Notes", offeredBy: [])
            #expect(vaultManager.acceptPendingShare(folder: otherShare, syncthingManager: syncthingManager, mergeConfirmed: true) == .accepted)
            try #require(await TestSupport.waitForFolderMarker(folderID: other, in: notes))
            let numbered = root.appendingPathComponent("Notes (2)", isDirectory: true)
            try FileManager.default.createDirectory(at: numbered, withIntermediateDirectories: false)
            try Data("# Someone else's\n".utf8).write(to: numbered.appendingPathComponent("other.md"))

            // The yes to the question about "Notes".
            let outcome = vaultManager.acceptPendingShare(folder: share, syncthingManager: syncthingManager, mergeConfirmed: true)
            if let folder = configured(asking) {
                _ = await TestSupport.waitForFolderMarker(folderID: asking, in: URL(fileURLWithPath: folder.path, isDirectory: true))
                #expect(
                    FolderPathReconciler.canonical(folder.path) != FolderPathReconciler.canonical(numbered.path),
                    "the yes for \"Notes\" accepted the share into \"Notes (2)\", which holds files (outcome \(outcome))"
                )
            }
        }
    }
}
