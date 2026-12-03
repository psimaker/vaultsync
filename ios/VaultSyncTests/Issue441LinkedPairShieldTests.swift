import Foundation
import Testing
@testable import VaultSync

/// The launch shield pauses each folder of a pair that overlaps on disk, once
/// (#45, decision 001), and never again after the user resumed it. A pair
/// whose paths differ only by a symbolic link overlaps as well. The shield
/// keys the folders by `FolderPathReconciler.canonical`, which resolves a
/// link in a path that exists, so it finds such a pair on its own and treats
/// it like one spelled alike (#441). These tests use the production
/// canonicalizer on real directories.
@Suite("The launch shield finds a pair that overlaps through a link (#441)")
struct Issue441LinkedPairShieldTests {

    private final class Spy {
        var autoPaused: Set<String> = []
        var setPausedCalls: [String] = []
    }

    private func env(_ spy: Spy) -> PathCollisionGuard.Environment {
        PathCollisionGuard.Environment(
            canonicalize: FolderPathReconciler.canonical,
            loadAutoPaused: { spy.autoPaused },
            markAutoPaused: { spy.autoPaused.insert($0) },
            setPaused: { id in
                spy.setPausedCalls.append(id)
                return nil
            }
        )
    }

    /// A directory of this test's own, removed when the test is done.
    private func sandbox() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("issue441-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("One directory under two spellings is paused once, and a resume is not fought")
    func oneDirectoryThroughALink() throws {
        let dir = try sandbox()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = dir.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        let alias = dir.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: vault)

        let spy = Spy()
        let first = PathCollisionGuard.pauseCollisions(
            folders: [(id: "a", path: vault.path, paused: false), (id: "b", path: alias.path, paused: false)],
            env: env(spy)
        )
        #expect(first == ["a", "b"])

        // The user resumed both to recover; the next launch leaves them alone.
        let second = PathCollisionGuard.pauseCollisions(
            folders: [(id: "a", path: vault.path, paused: false), (id: "b", path: alias.path, paused: false)],
            env: env(spy)
        )
        #expect(second.isEmpty)
        #expect(spy.setPausedCalls == ["a", "b"])
    }

    @Test("A folder inside another through a link above it is paused once with the other")
    func nestedThroughALink() throws {
        let dir = try sandbox()
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("Real", isDirectory: true)
        let inner = real.appendingPathComponent("Vault/Inner", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        let alias = dir.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
        let outerPath = real.appendingPathComponent("Vault").path
        let innerPath = alias.appendingPathComponent("Vault/Inner").path

        let spy = Spy()
        let paused = PathCollisionGuard.pauseCollisions(
            folders: [(id: "outer", path: outerPath, paused: false), (id: "inner", path: innerPath, paused: false)],
            env: env(spy)
        )
        #expect(paused == ["inner", "outer"])
        #expect(spy.autoPaused == ["inner", "outer"])
    }

    @Test("A link that leads beside another folder is no overlap")
    func linkBesideIsNoOverlap() throws {
        let dir = try sandbox()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = dir.appendingPathComponent("Vault", isDirectory: true)
        let other = dir.appendingPathComponent("VaultOther", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let alias = dir.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: other)

        let spy = Spy()
        let paused = PathCollisionGuard.pauseCollisions(
            folders: [(id: "a", path: vault.path, paused: false), (id: "b", path: alias.path, paused: false)],
            env: env(spy)
        )
        #expect(paused.isEmpty)
        #expect(spy.setPausedCalls.isEmpty)
    }
}
