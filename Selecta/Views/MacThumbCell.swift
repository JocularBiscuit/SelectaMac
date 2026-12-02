import SwiftUI

/// One grid cell — the Mac equivalent of iOS' ThumbCell, minus the
/// touch-only affordances (selection checkmark circle, long-press peek).
/// A blue focus ring shows keyboard focus instead.
struct MacThumbCell: View {
    let item: CardItem
    let isFocused: Bool
    var isSelected: Bool = false
    var showCheckbox: Bool = false
    /// Filename strip along the bottom edge (Settings → Viewing). An
    /// overlay, so the cell stays square and grid hit-testing is unchanged.
    var showFilename: Bool = false
    /// Decode size in device pixels; the grid raises it for large thumbnails.
    var maxPixel: CGFloat = 400
    var onNeedsRawCheck: ((String) -> Void)? = nil
    /// Non-nil while the project is in numbering mode: unnumbered cells
    /// show an empty circle where the number goes, and on hover a ghost
    /// badge with the number a click would give.
    var numbering: Numbering? = nil

    struct Numbering: Equatable {
        /// The number the next click on an unnumbered photo gets.
        var next: Int
    }

    @State private var isHovering = false
    @State private var image: PlatformImage?
    @State private var loadFailed = false

    var body: some View {
        // A shape-only base decides the size: an exact square of the column
        // width. The photo sits in an overlay, so `.scaledToFill()` can never
        // grow the cell (a ZStack would take the filled image's size and
        // spill wide photos sideways and tall ones into the next row).
        Rectangle()
            .fill(Theme.cell)
            .frame(minWidth: 0, maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
            .overlay { imageLayer }
            .clipped()
        .overlay(alignment: .bottom) { bottomScrim }
        .overlay(alignment: .bottom) { filenameStrip }
        .overlay(alignment: .bottomLeading) { ratingStars }
        .overlay(alignment: .topLeading) { typeBadge }
        .overlay(alignment: .topTrailing) { flagBadge }
        .overlay(alignment: .top) { postOrderBadge }
        .overlay {
            if item.kind == .video {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(radius: 3)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if showCheckbox {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Theme.accent : Theme.textSecondary)
                    .padding(5)
                    .padding(.bottom, bottomInset)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            Rectangle().strokeBorder(
                isSelected ? Theme.accent : (isFocused ? Theme.accent.opacity(0.6) : Theme.hairline),
                lineWidth: isSelected || isFocused ? 2 : 1
            )
        }
        .opacity(item.flag == .reject ? 0.35 : 1)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        // Marks change instantly, never animated (same rule as iOS).
        .animation(nil, value: item.rating)
        .animation(nil, value: item.flag)
        .animation(nil, value: item.label)
        .animation(nil, value: item.postOrder)
        .animation(nil, value: numbering)
        .animation(nil, value: isHovering)
        .animation(nil, value: isSelected)
        .animation(nil, value: isFocused)
        .task(id: "\(item.id)|\(Int(maxPixel))") {
            loadFailed = false
            // Show whatever is already decoded right away (any size), then swap
            // in the sharp one. No transition: same frame, just more pixels.
            if image == nil { image = ThumbnailStore.shared.cachedThumbnail(for: item) }
            let result = await ThumbnailStore.shared.thumbnail(for: item, maxPixel: maxPixel)
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if let result { image = result }
            }
            if result == nil, image == nil, item.kind != .video { loadFailed = true }
        }
        .task(id: item.id) {
            onNeedsRawCheck?(item.id)
        }
    }

    @ViewBuilder
    private var imageLayer: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .scaledToFill()
        } else if loadFailed {
            Image(systemName: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(Theme.textTertiary)
        } else if item.kind == .video {
            Image(systemName: "video.fill")
                .font(.title3)
                .foregroundStyle(Theme.textTertiary)
        } else {
            Image(systemName: "photo")
                .font(.title3)
                .foregroundStyle(Theme.textTertiary)
        }
        if isSelected {
            Theme.accent.opacity(0.15)
        }
    }

    private var showsTypeBadge: Bool {
        item.kind != .video && item.badge != "PHOTO"
    }

    @ViewBuilder
    private var typeBadge: some View {
        if showsTypeBadge {
            Text(item.badge)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(item.kind == .rawOnly ? Theme.rawBadge : Theme.textSecondary)
                .padding(.horizontal, 3)
                .padding(.vertical, 1.5)
                .background(Theme.scrim)
                .padding(3)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var bottomScrim: some View {
        if item.rating > 0 {
            LinearGradient(colors: [.clear, Theme.scrim], startPoint: .top, endPoint: .bottom)
                .frame(height: 26 + bottomInset)
                .allowsHitTesting(false)
        }
    }

    /// Height of the filename strip, so stars and the checkbox sit above it.
    private static let filenameStripHeight: CGFloat = 15
    private var bottomInset: CGFloat { showFilename ? Self.filenameStripHeight : 0 }

    @ViewBuilder
    private var filenameStrip: some View {
        if showFilename {
            Text(item.baseName)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: Self.filenameStripHeight, maxHeight: Self.filenameStripHeight)
                .background(Theme.scrim)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var ratingStars: some View {
        if item.rating > 0 {
            HStack(spacing: 1) {
                ForEach(0..<item.rating, id: \.self) { _ in
                    Image(systemName: "star.fill").font(.system(size: 8))
                }
            }
            .foregroundStyle(Theme.star)
            .padding(.leading, 4)
            .padding(.bottom, 4 + bottomInset)
            .allowsHitTesting(false)
        }
    }

    /// Posting-order number (top centre, clear of the type badge on the left
    /// and the pick/reject flag on the right). Only photos numbered in the
    /// open project have one.
    @ViewBuilder
    private var postOrderBadge: some View {
        if let number = item.postOrder {
            numberBadge(number)
        } else if let numbering {
            // Same size and place as the solid badge, so nothing moves.
            if isHovering {
                numberBadge(numbering.next).opacity(0.55)
                    .accessibilityHidden(true)
            } else {
                Circle()
                    .strokeBorder(.white.opacity(0.6), lineWidth: 1.5)
                    .background(Circle().fill(.black.opacity(0.15)))
                    .frame(width: 22, height: 22)
                    .padding(.top, 4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func numberBadge(_ number: Int) -> some View {
        Text(verbatim: "\(number)")
            .font(.system(size: 12, weight: .bold).monospacedDigit())
            .foregroundStyle(.black)
            .padding(.horizontal, 6)
            .frame(minWidth: 22, minHeight: 22)
            .background(Theme.accent, in: Capsule())
            .padding(.top, 4)
            .allowsHitTesting(false)
            .accessibilityLabel("Posting number \(number)")
    }

    @ViewBuilder
    private var flagBadge: some View {
        switch item.flag {
        case .pick:
            Image(systemName: "flag.fill")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Theme.pick)
                .padding(3)
                .background(Theme.scrim)
                .padding(3)
                .allowsHitTesting(false)
        case .reject:
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Theme.reject)
                .padding(3)
                .background(Theme.scrim)
                .padding(3)
                .allowsHitTesting(false)
        case .none:
            EmptyView()
        }
    }
}
