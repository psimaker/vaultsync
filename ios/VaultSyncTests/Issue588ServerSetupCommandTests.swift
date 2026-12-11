import Foundation
import Testing
@testable import VaultSync

/// An installed build cannot follow helper releases, so no app file names a
/// helper image. The manual path is the installer's preview, which prints the
/// image or release it installs on that server (decision 105).
@Suite("Server setup names no helper image (#588)")
struct Issue588ServerSetupCommandTests {

    @Test("No app source or string names a helper image (#588)")
    func noAppSourceNamesAHelperImage() throws {
        let appRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("VaultSync", isDirectory: true)
        let files = try #require(FileManager.default.enumerator(at: appRoot, includingPropertiesForKeys: nil))
        var scanned: [String] = []
        var naming: [String] = []
        for case let url as URL in files where ["swift", "strings"].contains(url.pathExtension) {
            scanned.append(url.lastPathComponent)
            if try String(contentsOf: url, encoding: .utf8).contains("ghcr.io/psimaker/vaultsync-notify") {
                naming.append(url.lastPathComponent)
            }
        }
        // A wrong root finds nothing, so the walk must have read the screen and the four string tables.
        #expect(scanned.contains("RelayServerSetupView.swift"))
        #expect(scanned.filter { $0 == "Localizable.strings" }.count == 4)
        #expect(naming.isEmpty, "a helper image is named in \(naming)")
    }

    @Test("The manual path previews the installer (#588)")
    @MainActor
    func theManualPathPreviewsTheInstaller() {
        #expect(RelayServerSetupView.installerCommand == "curl -fsSL https://vaultsync.eu/notify.sh | sh")
        #expect(RelayServerSetupView.previewCommand == "curl -fsSL https://vaultsync.eu/notify.sh | sh -s -- --dry-run")
    }
}
