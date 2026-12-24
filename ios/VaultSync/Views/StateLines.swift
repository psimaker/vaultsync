import SwiftUI

// The status lines of the redesign for the pages of a vault and of a device.

extension StatusLine {
    /// The state under the title of a vault's page. A state the app does not
    /// know has a question mark, because every mark names a status.
    init(vault state: VaultStatusModel.State) {
        self.init(
            glyph: state.status.map { .mark($0.mark) } ?? .symbol("questionmark.circle"),
            text: state.label.text,
            tone: state.status?.tone ?? .inactive
        )
    }
}

/// How a paired device can be reached, as the redesign shows it on its page.
enum DeviceState: CaseIterable {
    case connecting
    case paused
    case connected
    case offline

    /// In the order the page picks its words.
    init(isConnecting: Bool, isPaused: Bool, isConnected: Bool) {
        if isConnecting {
            self = .connecting
        } else if isPaused {
            self = .paused
        } else {
            self = isConnected ? .connected : .offline
        }
    }

    /// A connection does not show that notes arrived, so a connected device
    /// has no check mark; and one that is offline is not paused.
    var glyph: StatusLine.Glyph {
        switch self {
        case .connecting: .mark(.hourglass)
        case .paused: .mark(.bars)
        case .connected: .symbol("laptopcomputer")
        case .offline: .symbol("clock")
        }
    }
}
