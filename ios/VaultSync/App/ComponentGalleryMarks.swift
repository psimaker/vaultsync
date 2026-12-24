import SwiftUI

#if DEBUG
/// Every `VaultMark` beside text of two sizes, and `StatusLine` for every
/// status and tone, on the page and on a surface.
struct MarkSamples: View {
    var body: some View {
        GalleryCaption("Marks: beside body and large-title text")
        ForEach(VaultMark.allCases, id: \.self) { mark in
            VaultFlowLayout(spacing: VaultSpacing.xl) {
                HStack {
                    VaultMarkView(mark)
                    Text(mark.rawValue)
                }
                HStack {
                    VaultMarkView(mark, side: 48, relativeTo: .largeTitle)
                    Text("Aa")
                        .font(.largeTitle)
                }
            }
            .foregroundStyle(Color.vaultLabel)
        }
        GalleryCaption("Status line: every status, on the page")
        statusLines
        GalleryCaption("Status line: every status, on a surface")
        surface { statusLines }
        GalleryCaption("Status line: long texts, on the page and on a surface")
        longLine
        surface { longLine }
        GalleryCaption("Status line: own mark, in every tone")
        ForEach(VaultTone.galleryCases, id: \.self) { tone in
            StatusLine(mark: .note, text: tone.galleryName, tone: tone)
        }
        GalleryCaption("Status line: without a glyph")
        StatusLine(glyph: nil, text: "Connected", tone: .inactive)
    }

    private var statusLines: some View {
        ForEach(SyncStatus.allCases, id: \.self) { status in
            StatusLine(status: status)
            StatusLine(status: status, detail: "Today at 9:41")
        }
    }

    private var longLine: some View {
        StatusLine(mark: .triangle, text: GalleryText.longTitle, tone: .attention, detail: GalleryText.longMessage)
    }

    private func surface(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: VaultSpacing.m) {
            content()
        }
        .padding(VaultSpacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.vaultSurface)
    }
}
#endif
