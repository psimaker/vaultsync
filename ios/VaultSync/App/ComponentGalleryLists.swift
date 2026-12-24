import SwiftUI

#if DEBUG
/// The pieces of `Views/VaultListComponents.swift`, in each state they have.
struct ListRowSamples: View {
    @State private var isOn = true
    @State private var isOff = false
    @State private var empty = ""
    @State private var filled = "Invitation"
    /// As in `ListSamples`: a list on a scrolling page takes the height of
    /// its content.
    @State private var height: CGFloat = 1200

    var body: some View {
        VaultFlatList {
            SwiftUI.Section {
                VaultListToggle(title: "Git repository", detail: "12.6 MB — 480 files", isOn: $isOn)
                VaultListToggle(title: GalleryText.longTitle, detail: GalleryText.longMessage, isOn: $isOff)
                Text("Compare the fingerprint").vaultListLabel()
                VaultListText(title: "*.tmp", detail: nil, isMonospaced: true)
                VaultListText(title: "Daily/2026-10-05.md", detail: "+ conflict copies", isMonospaced: true)
            } header: {
                VaultListHeader("Toggles and texts")
            }
            SwiftUI.Section {
                VaultListStatus(text: "The helper runs", systemImage: "checkmark.seal.fill", tone: .success)
                VaultListStatus(text: "Filters are unavailable", systemImage: "exclamationmark.triangle", tone: .attention)
                VaultListStatus(text: "The check found a conflict", systemImage: "xmark.shield", tone: .error)
                VaultListStatus(text: "Checking", systemImage: "hourglass", tone: .attention, mark: .hourglass)
                VaultListStatusLine(glyph: .symbol("circle"), text: "Not checked", tone: .inactive)
                VaultListFact("Local or VPN pairing only", systemImage: "lock.shield")
                VaultListFact(GalleryText.longMessage, systemImage: "hand.raised")
            } header: {
                VaultListHeader("States and facts")
            } footer: {
                Text(GalleryText.longMessage)
                    .vaultListNote()
            }
            SwiftUI.Section {
                Group {
                    Text(GalleryText.longMessage)
                    Text("A shorter note.")
                }
                .vaultListNotes(released: .caption)
            } header: {
                VaultListHeader("Notes")
            }
            SwiftUI.Section {
                field("Paste the invitation", text: $empty)
                field("Paste the invitation", text: $filled)
                Button("Use the invitation") {}
                    .vaultListButton(.primary)
                Button("Scan instead") {}
                    .vaultListButton()
                Button("Scan instead, disabled") {}
                    .vaultListButton()
                    .disabled(true)
                Button("Reset", role: .destructive) {}
                    .vaultListButton(.destructive)
            } header: {
                VaultListHeader("Fields and buttons")
            }
        }
        .onScrollGeometryChange(for: CGFloat.self, of: \.contentSize.height) { _, contentHeight in
            height = max(contentHeight, 1)
        }
        .scrollDisabled(true)
        .scrollContentBackground(.hidden)
        .frame(height: height)
        // The list brings the page's margins itself.
        .padding(.horizontal, -VaultSpacing.gutter)
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        SecureField(title, text: text, prompt: .vaultListPrompt(title))
            .vaultListField()
    }
}
#endif
