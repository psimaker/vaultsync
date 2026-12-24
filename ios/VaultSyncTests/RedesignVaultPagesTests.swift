import SwiftUI
import Testing
import UIKit
@testable import VaultSync

/// What the pages of a vault and of a device choose in the redesign
/// (decision 114).
@Suite("The redesign names the state of a vault and of a device on its page")
@MainActor
struct RedesignVaultPagesTests {
    @Test("A vault's line has the mark, the word and the tone of its status", arguments: SyncStatus.allCases)
    func vaultWithStatus(status: SyncStatus) {
        let line = StatusLine(vault: .init(status: status, label: .conflicts(2)))
        #expect(line.glyph == .mark(status.mark))
        #expect(line.text == "2 conflicts")
        #expect(line.tone == status.tone)
        #expect(line.detail == nil)
    }

    @Test("A vault whose state is not known has a question mark and no status color")
    func vaultWithoutStatus() {
        let line = StatusLine(vault: VaultStatusModel.derive(.init(
            engineState: nil, folderPaused: false, unreachable: false, conflictCount: 0, hasCompletedSync: true
        )))
        #expect(line.glyph == .symbol("questionmark.circle"))
        #expect(line.text == "Unknown")
        #expect(line.tone == .inactive)
    }

    @Test("Connecting comes before paused, and paused before connected")
    func deviceStates() {
        #expect(DeviceState(isConnecting: true, isPaused: true, isConnected: true) == .connecting)
        #expect(DeviceState(isConnecting: false, isPaused: true, isConnected: true) == .paused)
        #expect(DeviceState(isConnecting: false, isPaused: false, isConnected: true) == .connected)
        #expect(DeviceState(isConnecting: false, isPaused: false, isConnected: false) == .offline)
    }

    @Test("Only a paused device has the pause mark, and a connected one has no check mark")
    func deviceGlyphs() {
        #expect(DeviceState.paused.glyph == .mark(.bars))
        #expect(DeviceState.connecting.glyph == .mark(.hourglass))
        for state in [DeviceState.connected, .offline] {
            guard case .symbol(let name) = state.glyph else {
                Issue.record("\(state) has the mark of a sync status")
                continue
            }
            #expect(UIImage(systemName: name) != nil)
        }
        #expect(DeviceState.connected.glyph != DeviceState.offline.glyph)
    }

    @Test("The shown Device ID can break after each group and keeps every character")
    func deviceIDLineBreaks() {
        let id = "P7DHKQX-2LZC4VN-YB5TQ3M"
        let shown = MonoField.breakingAtHyphens(id)
        #expect(shown.split(separator: "\u{200B}") == ["P7DHKQX-", "2LZC4VN-", "YB5TQ3M"])
        #expect(shown.replacingOccurrences(of: "\u{200B}", with: "") == id)
    }
}
