import SwiftUI
import Testing
@testable import VaultSync

/// The redesign fills one button per screen (decision 114).
@Suite("The setup checklist fills the button of its first missing essential")
struct SetupChecklistMainActionTests {
    private func item(
        _ requirement: SetupChecklistViewModel.Requirement, isComplete: Bool = false, isOptional: Bool = false,
        action: SetupChecklistViewModel.ChecklistAction? = nil
    ) -> SetupChecklistViewModel.ChecklistItem {
        .init(
            requirement: requirement, title: "", description: "", remediation: "",
            isOptional: isOptional, isComplete: isComplete, action: action
        )
    }

    @Test("An essential that is done, or that has no button, is passed over")
    func firstMissingEssential() {
        let items = [
            item(.obsidianConnected, isComplete: true, action: .connectObsidian),
            item(.syncthingRunning),
            item(.desktopDeviceAdded, action: .addDevice),
            item(.firstShareDetectedOrAccepted, action: .addDevice),
        ]
        #expect(SetupChecklistView.mainItem(of: items) == .desktopDeviceAdded)
    }

    @Test("An optional item never gets the filled button")
    func optionalItem() {
        let plus = item(.relayConfigured, isOptional: true, action: .openRelayTab)
        #expect(SetupChecklistView.mainItem(of: [plus]) == nil)
        #expect(SetupChecklistView.mainItem(of: [plus, item(.obsidianConnected, action: .connectObsidian)]) == .obsidianConnected)
    }
}

@Suite("The setup status sheet keeps its released title")
struct SetupChecklistSheetTitleTests {
    @Test("Large in the released look, in the bar in the redesign")
    func titleMode() {
        #expect(SetupChecklistSheet.titleMode(in: .classic) == .large)
        #expect(SetupChecklistSheet.titleMode(in: .next) == .inline)
    }
}
