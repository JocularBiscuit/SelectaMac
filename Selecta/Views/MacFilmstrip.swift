import SwiftUI

/// Thumbnail strip along the bottom of the loupe, the Mac port of iOS'
/// FilmstripView. The current photo has an accent ring; clicking a thumb
/// jumps to it; the strip keeps the current photo centred.
struct MacFilmstrip: View {
    @Bindable var library: Library
    let itemIDs: [String]
    let currentID: String
    var onSelect: (String) -> Void

    static let height: CGFloat = 64

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 2) {
                    ForEach(itemIDs, id: \.self) { id in
                        if let item = library.item(id: id) {
                            Button {
                                onSelect(id)
                            } label: {
                                MacFilmstripThumb(item: item, isCurrent: id == currentID)
                            }
                            .buttonStyle(.plain)
                            .focusable(false)
                            .id(id)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .frame(height: Self.height)
            .background(Theme.surface.opacity(0.92))
            .overlay(alignment: .top) { Theme.hairline.frame(height: 1) }
            .onChange(of: currentID) { _, id in
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .onAppear { proxy.scrollTo(currentID, anchor: .center) }
        }
    }
}

private struct MacFilmstripThumb: View {
    let item: CardItem
    let isCurrent: Bool
    @State private var image: PlatformImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.cell)
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).antialiased(true).scaledToFill()
            } else {
                Image(systemName: item.kind == .video ? "video.fill" : "photo")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .frame(width: 52, height: 52)
        .clipped()
        .opacity(item.flag == .reject ? 0.35 : 1)
        .overlay(alignment: .bottomLeading) {
            if item.rating > 0 {
                Text(verbatim: "\(item.rating)★")
                    .font(.system(size: 8, weight: .bold).monospaced())
                    .foregroundStyle(Theme.star)
                    .padding(2)
                    .background(Theme.scrim)
            }
        }
        // Inner stroke so the ring never changes the thumb's size.
        .overlay {
            Rectangle().strokeBorder(isCurrent ? Theme.accent : Color.clear, lineWidth: 2)
        }
        .contentShape(Rectangle())
        .animation(nil, value: item.rating)
        .animation(nil, value: item.flag)
        .animation(nil, value: isCurrent)
        .task(id: item.id) {
            image = await ThumbnailStore.shared.thumbnail(for: item, maxPixel: CGFloat(ImageSizing.thumbBucket(points: 52, scale: ImageSizing.currentScale)))
        }
    }
}
