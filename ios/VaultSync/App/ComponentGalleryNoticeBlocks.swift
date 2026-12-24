import SwiftUI

#if DEBUG
/// `NoticeBlock` with every kind of glyph, on the page and on a wash, with
/// one and with several actions, and with long texts.
struct NoticeBlockSamples: View {
    var body: some View {
        GalleryCaption("On the page: symbol, mark, spinner")
        NoticeBlock(glyph: .symbol("tray.and.arrow.down"), title: "Symbol") {
            message("Shared by: Home Server")
        } actions: {
            Button("Accept") {}.buttonStyle(.vault(.primary, compact: true))
            Button("Ignore") {}.buttonStyle(.vault(.neutral, compact: true))
        }
        NoticeBlock(glyph: .mark(.triangle), title: "Mark", tone: .attention) {
            StatusChip(text: "Needs Attention", tone: .attention)
        } actions: {}
        NoticeBlock(glyph: .spinner, title: "Spinner") {} actions: {}
        GalleryCaption("On a wash: mark and symbol")
        NoticeBlock(glyph: .mark(.octagon), title: GalleryText.longTitle, tone: .error, hasWash: true) {
            message(GalleryText.longMessage)
        } actions: {
            Button("Remove") {}.buttonStyle(.vault(.destructive, compact: true))
        }
        NoticeBlock(glyph: .symbol("eye.slash"), title: "Symbol", tone: .attention, hasWash: true) {
            message("Shared by: Home Server")
        } actions: {
            Button("Select Folder") {}.buttonStyle(.vault(.tinted, compact: true))
        }
        GalleryCaption("Glyph beside its text")
        GlyphBesideText {
            VaultMarkView(.check).centeredOnFirstLine()
            Text(GalleryText.longTitle)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(Color.vaultSecondaryLabel)
    }
}
#endif
