import SwiftUI
import Testing
import UIKit
@testable import VaultSync

/// The list gave the row of a paired target less height than its texts need. One of
/// them then ended in "…", at the default text size the title of a button.
@Suite("The row of a paired target shows its texts whole (#681)")
@MainActor
struct Issue681PairedTargetRowTests {

    /// Every state a pairing can show, each in a row of its own.
    static let pairings = DesignPreviewFixture.Pairing.allCases.filter { $0 != .lost }

    /// The sizes of what the page draws in the row of each pairing, where no row is
    /// lower than the given height. The preview reads its pairings from the defaults.
    static func drawn(size: DynamicTypeSize, width: CGFloat, minRowHeight: CGFloat) throws -> [String: [CGSize]] {
        let arguments = [
            "uiaudit-fixture": UIAuditFixture.designPreview,
            "design-preview-settings-page": DesignPreviewFixture.SettingsPage.diagnostics.rawValue,
            "design-preview-pairings": pairings.map(\.rawValue).joined(separator: ","),
        ]
        arguments.forEach { UserDefaults.standard.set($0.value, forKey: $0.key) }
        defer { arguments.keys.forEach(UserDefaults.standard.removeObject) }

        let controller = try #require(DesignPreviewFixture.diagnosticsController)
        controller.refresh()
        let manager = SyncthingManager()
        DesignPreviewFixture.seedDiagnostics(syncthingManager: manager)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        // High enough for every row: a list makes only the cells it shows.
        window.frame = CGRect(x: 0, y: 0, width: width, height: 80_000)
        window.rootViewController = UIHostingController(
            rootView: ControlledDiagnosticsView(syncthingManager: manager)
                .environment(\.defaultMinListRowHeight, minRowHeight)
                .dynamicTypeSize(size))
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()

        let list = try #require(collectionView(in: window))
        var drawn: [String: [CGSize]] = [:]
        for (item, record) in controller.records.enumerated() {
            // The first section is the page's explanation.
            let row = try #require(list.cellForItem(at: IndexPath(item: item, section: 1)), "no row \(item)")
            drawn[record.folderID] = sizes(in: row.contentView.layer)
        }
        return drawn
    }

    static func collectionView(in view: UIView) -> UICollectionView? {
        view as? UICollectionView ?? view.subviews.lazy.compactMap(collectionView).first
    }

    /// Of the layers that hold no other: the texts, the symbols, and the buttons' shapes.
    static func sizes(in layer: CALayer) -> [CGSize] {
        guard let inner = layer.sublayers, !inner.isEmpty else { return [layer.bounds.size] }
        return inner.flatMap(sizes)
    }

    @Test("A row with room to spare draws nothing higher", arguments: [
        DynamicTypeSize.large, .xxxLarge, .accessibility1, .accessibility2, .accessibility3, .accessibility5,
    ], [CGFloat(375), 402])
    func textsAreWhole(size: DynamicTypeSize, width: CGFloat) throws {
        let listed = try Self.drawn(size: size, width: width, minRowHeight: 0)
        let roomy = try Self.drawn(size: size, width: width, minRowHeight: 3_500)
        #expect(listed.count == Self.pairings.count)
        for (pairing, sizes) in listed {
            let withRoom = try #require(roomy[pairing])
            #expect(!sizes.isEmpty && sizes.count == withRoom.count, "\(pairing)")
            // A shape's edges are rounded to pixels where it stands; a line is 12 pt at least.
            let cut = zip(sizes, withRoom).filter { $1.height > $0.height + 2 }
            #expect(cut.isEmpty, "\(pairing): \(cut.map { "\($0.height) of \($1.height) pt" })")
        }
    }
}
