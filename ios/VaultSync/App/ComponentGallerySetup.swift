import SwiftUI

#if DEBUG
/// The shared pieces of `Views/SetupComponents.swift`, in each state they have.
struct SetupSamples: View {
    @State private var empty = ""
    @State private var filled = "Research"

    var body: some View {
        GalleryCaption("Step title, next to a page title of the released look")
        SetupTitle(text: "Enter the code from your Hub", released: .title)
        GalleryCaption("Rings: open, and with the number of a step")
        HStack(spacing: VaultSpacing.l) {
            SetupRing()
            SetupRing(number: 1)
            SetupRing(number: 3)
        }
        GalleryCaption("A mark with its text")
        SetupMarkedText {
            SetupRing(number: 1)
        } content: {
            Text(GalleryText.longTitle)
                .font(.body.weight(.semibold))
            Text(GalleryText.longMessage)
                .font(.subheadline)
        }
        GalleryCaption("Text fields: empty and filled")
        TextField("Folder name", text: $empty, prompt: Text("Folder name").foregroundStyle(Color.vaultSecondaryLabel))
            .vaultField()
        TextField("Folder name", text: $filled)
            .vaultField()
        GalleryCaption("Frames: at rest and active")
        ForEach([false, true], id: \.self) { isActive in
            Text(isActive ? "Active" : "At rest")
                .foregroundStyle(Color.vaultLabel)
                .padding(VaultSpacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .vaultFieldFrame(isActive: isActive)
        }
        GalleryCaption("Hints: without and with a symbol")
        SetupHint("Codes last 24 hours and work only on the Hub’s local network.")
        SetupHint(GalleryText.longMessage, systemImage: "lock")
        GalleryCaption("Notice of a setup step, in every tone")
        ForEach(VaultTone.galleryCases, id: \.self) { tone in
            SetupNotice(systemImage: "folder", text: tone.galleryName, tone: tone)
        }
    }
}
#endif
