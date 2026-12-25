import SwiftUI
import Testing
import UIKit
@testable import VaultSync

/// What the home screen chooses in each design revision (decision 114).
@Suite("Each design revision has its own form of the home screen")
@MainActor
struct RedesignHomeScreenTests {
    typealias Issue = SyncthingManager.SyncIssueItem

    static let folder = HomeAction.chooseFolder(for: "access")
    static let share = HomeAction.acceptShare(id: "recipes")
    static let issue = HomeAction.resolveIssue(id: "stale")
    static let ask = HomeAction.answerAsk("notifications")

    // MARK: The filled button

    @Test("Selecting the folder comes before a share, a share before an issue, and an ask comes last")
    func filledActionByKind() {
        #expect(HomeAction.filled(of: [Self.ask, Self.issue, Self.share, Self.folder]) == Self.folder)
        #expect(HomeAction.filled(of: [Self.ask, Self.issue, Self.share]) == Self.share)
        #expect(HomeAction.filled(of: [Self.ask, Self.issue]) == Self.issue)
        #expect(HomeAction.filled(of: [Self.ask]) == Self.ask)
        #expect(HomeAction.filled(of: []) == nil)
    }

    @Test("Of two actions of one kind the first on the screen is filled")
    func filledActionByPlace() {
        let second = HomeAction.acceptShare(id: "travel")
        #expect(HomeAction.filled(of: [Self.share, second]) == Self.share)
        #expect(HomeAction.filled(of: [second, Self.share]) == second)
    }

    @Test("The released look fills every action; the redesign fills one and draws the others as text")
    func buttonKinds() {
        for action in [Self.folder, Self.share, Self.issue, Self.ask] {
            #expect(action.buttonKind(filled: nil, in: .classic) == .primary)
            #expect(action.buttonKind(filled: Self.share, in: .classic) == .primary)
            #expect(action.buttonKind(filled: Self.share, in: .next) == (action == Self.share ? .primary : .tinted))
        }
    }

    static func pending(_ id: String) -> SyncthingManager.PendingFolderInfo {
        .init(id: id, label: id, offeredBy: [])
    }

    @Test("The accept of a share that waits for its confirmation is never the filled button")
    func acceptActions() {
        let shares = ["recipes", "travel"].map(Self.pending)
        #expect(PendingSharesView.acceptActions(for: shares, awaiting: []) == [Self.share, .acceptShare(id: "travel")])
        #expect(PendingSharesView.acceptActions(for: shares, awaiting: ["recipes"]) == [.acceptShare(id: "travel")])
    }

    static func issue(_ kind: Issue.Kind) -> Issue {
        Issue(kind: kind, title: "", message: "", remediation: "", severity: .warning, count: 1, folderID: nil, deviceID: nil)
    }

    @Test("An issue names an action exactly where its card has a first button")
    func issueActions() {
        let manager = SyncthingManager()
        func action(_ kind: Issue.Kind) -> HomeAction? {
            SyncIssuesView.mainAction(for: Self.issue(kind), syncthingManager: manager)
        }
        for kind in [Issue.Kind.pathCollision, .nestedFolders, .pendingShares, .conflicts, .vaultInSelectedFolderItself] {
            #expect(action(kind) == nil, "\(kind)")
        }
        #expect(action(.disconnectedPeers) == .resolveIssue(id: Self.issue(.disconnectedPeers).id))
        #expect(action(.staleSync) == nil)
        #expect(action(.backgroundSync) == nil)
        manager._testSetFolders([.init(id: "notes", label: "Notes", path: "/tmp/notes", type: "sendreceive", paused: false, deviceIDs: [])])
        #expect(action(.staleSync) == .resolveIssue(id: Self.issue(.staleSync).id))
        #expect(action(.backgroundSync) == .resolveIssue(id: Self.issue(.backgroundSync).id))
    }

    static func failed(_ message: String) -> SyncthingManager.FolderStatusInfo {
        .init(payload: .init(
            state: "error", stateChanged: "2026-12-01T10:00:00Z", completionPct: 0,
            globalBytes: 0, globalFiles: 0, localBytes: 0, localFiles: 0, needBytes: 0, needFiles: 0, inProgressBytes: 0,
            errorReason: "unknown_error", errorMessage: message, errorPath: nil, errorChanged: nil
        ))
    }

    @Test("Failed vaults offer a rescan only while one of them can be helped by it (#65)")
    func rescanOfFailedVaults() {
        let manager = SyncthingManager()
        let issue = Self.issue(.folderErrors)
        let markerLost = Self.failed(FolderMarkerMissingMappingTests.rawEngineText)
        manager._testSetFolderStatuses(["a": markerLost])
        #expect(!manager.hasRescanableFolderErrors)
        #expect(SyncIssuesView.mainAction(for: issue, syncthingManager: manager) == nil)
        manager._testSetFolderStatuses(["a": markerLost, "b": Self.failed("database is locked")])
        #expect(manager.hasRescanableFolderErrors)
        #expect(SyncIssuesView.mainAction(for: issue, syncthingManager: manager) == .resolveIssue(id: issue.id))
    }

    @Test("A notice about the selected folder names the picker exactly while the picker is offered (#310)", arguments: [
        SyncthingManager.SelectedFolderVaults.known([]), .known(["notes"]), .unknown,
    ])
    func pickerOfTheSelectedFolder(vaults: SyncthingManager.SelectedFolderVaults) {
        let manager = SyncthingManager()
        manager._previewSelectedFolderVaults = vaults
        for kind in [Issue.Kind.selectedFolderNotObsidiansOwn, .vaultInSelectedFolderItself] {
            let issue = Self.issue(kind)
            let offered = kind == .selectedFolderNotObsidiansOwn && vaults == .known([])
            #expect(SyncthingManager.noticeOffersFolderPicker(issue, selectedFolderVaults: vaults) == offered)
            #expect(SyncIssuesView.mainAction(for: issue, syncthingManager: manager) == (offered ? .chooseFolder(for: issue.id) : nil))
        }
    }

    // MARK: Symbols

    @Test("The redesign draws the outline of a filled symbol, and any other symbol as it is")
    func symbolNames() {
        #expect("eye.slash.fill".symbolName(in: .classic) == "eye.slash.fill")
        #expect("eye.slash.fill".symbolName(in: .next) == "eye.slash")
        #expect("folder".symbolName(in: .next) == "folder")
    }

    @Test("Every event has a symbol in both revisions", arguments: [
        SyncEventItem.Kind.scanStarted, .scanCompleted, .syncStarted, .syncCompleted, .fileSynced,
        .deviceConnected, .deviceDisconnected, .folderError, .fileError, .summary,
    ])
    func eventSymbols(kind: SyncEventItem.Kind) {
        let event = SyncEventItem(
            id: 0, kind: kind, date: .now, title: "", detail: "", folderID: nil, deviceID: nil, filePath: nil
        )
        for revision in [DesignRevision.classic, .next] {
            #expect(UIImage(systemName: event.symbolName.symbolName(in: revision)) != nil)
        }
    }

    @Test("An issue shows the mark of its severity, or the outline of a symbol of its own")
    func issueGlyphs() {
        let triangle = "exclamationmark.triangle.fill"
        #expect(SyncIssuesView.glyph(of: triangle, severity: .warning) == .mark(.triangle))
        #expect(SyncIssuesView.glyph(of: triangle, severity: .critical) == .mark(.octagon))
        #expect(SyncIssuesView.glyph(of: "eye.slash.fill", severity: .critical) == .symbol("eye.slash"))
    }

    @Test("A share shows whether it is ready, waits, or needs a decision")
    func shareGlyphs() {
        #expect(PendingSharesView.glyph(awaiting: false, needsDecision: false) == .symbol("tray.and.arrow.down"))
        #expect(PendingSharesView.glyph(awaiting: true, needsDecision: false) == .mark(.hourglass))
        #expect(PendingSharesView.glyph(awaiting: false, needsDecision: true) == .mark(.triangle))
    }

    // MARK: Layout

    @Test("A glyph moves above its text at the accessibility sizes only", arguments: DynamicTypeSize.allCases)
    func glyphPlacement(size: DynamicTypeSize) {
        #expect(GlyphBesideText<EmptyView>.stacks(at: size) == (size >= .accessibility1))
        #expect(NoticeWash.margin(at: size) == (size >= .accessibility1 ? 8 : 14))
    }

    @Test("The redesign puts the large title on the content's margin; the released look leaves the bar alone", arguments: [
        (width: 402, margin: 24), (width: 834, margin: 77),
    ])
    func titleMargin(width: CGFloat, margin: CGFloat) {
        #expect(NavigationBarMargin.margin(in: .classic, width: width) == nil)
        #expect(NavigationBarMargin.margin(in: .next, width: width) == margin)
    }

    @Test("A large title that the content's margin would cut off keeps the system's margin")
    func longTitleMargin() {
        #expect(NavigationBarMargin.margin(in: .next, width: 402, titleWidth: 354) == 24)
        #expect(NavigationBarMargin.margin(in: .next, width: 402, titleWidth: 370) == 16)
        #expect(NavigationBarMargin.margin(in: .classic, width: 402, titleWidth: 370) == nil)
    }

    @Test("The bar of a page's navigation stack takes the margin when the page appears and when its width changes")
    func titleMarginReachesTheBar() {
        let page = UIViewController()
        let controller = NavigationBarMargin.Controller()
        page.addChild(controller)
        let navigation = UINavigationController(rootViewController: page)
        controller.view.frame.size.width = 402
        controller.viewIsAppearing(false)
        #expect(navigation.navigationBar.directionalLayoutMargins.leading == 24)
        controller.view.frame.size.width = 834
        controller.viewWillLayoutSubviews()
        let margins = navigation.navigationBar.directionalLayoutMargins
        #expect(margins.leading == 77 && margins.trailing == 77)
    }

    @Test("The guidance on the released cards keeps its size")
    func releasedHints() {
        #expect(Font.noticeHint == .footnote)
        #expect(Font.noticeLink == .footnote)
    }

    @Test("The component gallery shows the notice block")
    func isInTheGallery() throws {
        let gallery = try ComponentGalleryTests.source("App/ComponentGalleryNoticeBlocks.swift")
        #expect(gallery.contains("NoticeBlock(") && gallery.contains("GlyphBesideText {"))
        #expect(try ComponentGalleryTests.source("App/ComponentGallery.swift").contains("NoticeBlockSamples()"))
    }
}
