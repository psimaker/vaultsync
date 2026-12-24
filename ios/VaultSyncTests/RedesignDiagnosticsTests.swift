import Testing
@testable import VaultSync

/// What the diagnostics page shows for each state. The released look colors a
/// state's word by its tone; the redesign adds the mark.
@Suite("The diagnostics page tells its states apart in both design revisions")
struct RedesignDiagnosticsTests {
    typealias State = DiagnosticsPairingRecord.State

    @Test("Every pairing state has its released tone and a mark", arguments: [
        (State.active, VaultTone.success, StatusLine.Glyph.mark(.check)),
        (.namespaceActive, .success, .mark(.check)),
        (.revoked, .inactive, .symbol("nosign")),
        (.acceptanceReceived, .attention, .mark(.triangle)),
        (.namespaceEnablementPrepared, .attention, .mark(.triangle)),
        (.namespaceAwaitingOperator, .attention, .mark(.triangle)),
        (.namespaceAuthorizationRefreshRequired, .attention, .mark(.triangle)),
        (.finalizeAcknowledged, .attention, .mark(.hourglass)),
        (.readyAcknowledged, .attention, .mark(.hourglass)),
        (.namespaceAuthorizationPrepared, .attention, .mark(.hourglass)),
        (.namespaceAuthorizationRefreshPrepared, .attention, .mark(.hourglass)),
        (.requestPrepared, .error, .mark(.hourglass)),
        (.finalizePrepared, .error, .mark(.hourglass)),
        (.receiptPrepared, .error, .mark(.hourglass)),
        (.activatePrepared, .error, .mark(.hourglass)),
        (.abortPrepared, .error, .mark(.hourglass)),
        (.lifecyclePending, .error, .mark(.hourglass)),
        (.revocationPrepared, .error, .mark(.hourglass)),
    ])
    func pairing(state: State, tone: VaultTone, glyph: StatusLine.Glyph) {
        #expect(ControlledDiagnosticsView.tone(of: state) == tone)
        #expect(ControlledDiagnosticsView.glyph(of: state) == glyph)
    }

    @Test("Every capability state has its released tone and a mark of its own")
    func capability() {
        let states: [DiagnosticsPairingController.CapabilityState] = [.notChecked, .checking, .available, .unavailable, .unsupported]
        #expect(states.map(ControlledDiagnosticsView.tone) == [.inactive, .inactive, .success, .attention, .error])
        let glyphs: [StatusLine.Glyph] = [
            .symbol("circle"), .mark(.hourglass), .mark(.check), .mark(.triangle), .mark(.octagon),
        ]
        #expect(states.map(ControlledDiagnosticsView.glyph) == glyphs)
    }

    @Test("Only a check that runs is waited for; the others have their released tone")
    func upload() {
        typealias Phase = DiagnosticsPairingController.UploadPhase
        let running: [Phase] = [.preflighting, .checking, .uploadObserved]
        let ended: [Phase] = [
            .downloadObserved, .roundtripConfirmed, .cancelled, .timedOut, .interrupted, .unavailable,
            .conflict, .rateLimited, .unsupported,
        ]
        #expect(running.allSatisfy(ControlledDiagnosticsView.isRunning))
        #expect(!ended.contains(where: ControlledDiagnosticsView.isRunning))
        #expect(running.map(ControlledDiagnosticsView.tone) == [.attention, .attention, .success])
        #expect(ended.map(ControlledDiagnosticsView.tone) == [
            .success, .success, .attention, .attention, .attention, .attention, .error, .error, .error,
        ])
    }

    @Test("The redesign fills one button: the first pairing's that waits, or making the first pairing")
    func filledButton() {
        #expect(DiagnosticsFilledButton.button(needsReset: false, hasPairings: false, waitingPairings: []) == .newPairing)
        #expect(DiagnosticsFilledButton.button(needsReset: false, hasPairings: true, waitingPairings: []) == nil)
        #expect(DiagnosticsFilledButton.button(needsReset: false, hasPairings: true, waitingPairings: ["b", "a"]) == .pairing("b"))
        #expect(DiagnosticsFilledButton.button(needsReset: true, hasPairings: false, waitingPairings: []) == nil)
        #expect(DiagnosticsFilledButton.button(needsReset: true, hasPairings: true, waitingPairings: ["a"]) == nil)
    }
}
