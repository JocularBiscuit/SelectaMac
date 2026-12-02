import SwiftUI

/// Rehearse a posting order the way people will see it: as a story you
/// click through, a carousel post you page, or the profile grid after
/// posting one by one. Opens at the photo you were on in the grid, and
/// ⌥←/⌥→ (or a drag in the grid) moves a photo in the posting order.
struct MacPostPreviewView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case story = "Story"
        case post = "Post"
        case grid = "Grid"
        var id: String { rawValue }
    }

    let title: String
    /// Live source (reordering writes through it); nil for a fixed list.
    let library: Library?
    private let fixedItems: [CardItem]
    @State var mode: Mode = .story
    @State private var currentID: String?

    @Environment(\.dismiss) private var dismiss

    /// Live preview that can reorder, starting at `startID` (nil → 1).
    init(title: String, library: Library, startID: String? = nil) {
        self.title = title
        self.library = library
        self.fixedItems = []
        _currentID = State(initialValue: startID)
    }

    /// Fixed list, no reordering.
    init(title: String, items: [CardItem]) {
        self.title = title
        self.library = nil
        self.fixedItems = items
        _currentID = State(initialValue: nil)
    }

    private var items: [CardItem] { library?.numberedItems ?? fixedItems }

    var body: some View {
        VStack(spacing: 0) {
            MacPreviewContent(title: title, library: library, fixedItems: fixedItems,
                              mode: mode, currentID: $currentID)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            bottomBar
        }
        .focusable()
        .focusEffectDisabled()
        // The story, post and grid views handle their keys first and pass
        // everything else up to here.
        .onKeyPress(phases: .down) { press in
            guard press.modifiers.isEmpty,
                  let next = Mode.allCases.first(where: {
                      ShortcutCatalog.previewMode($0).keys.lowercased() == press.characters.lowercased()
                  })
            else { return .ignored }
            mode = next
            return .handled
        }
        .frame(minWidth: 680, idealWidth: 760, minHeight: 680, idealHeight: 820)
        .background(Color.black)
        .preferredColorScheme(.dark)
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Picker("Preview", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)
            // One hint under each segment (S / P / G).
            .overlay {
                HStack(spacing: 0) {
                    ForEach(Mode.allCases) { mode in
                        Color.clear
                            .shortcutHint(ShortcutCatalog.previewMode(mode), alignment: .top, outset: 14)
                    }
                }
            }
            Spacer()
            // Fixed height so a longer hint never moves the buttons.
            Text(hint)
                .font(.caption)
                .foregroundStyle(Theme.textTertiary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .frame(height: 30)
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .shortcutHint(ShortcutCatalog.closeSheet, alignment: .top)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.surface)
        .overlay(alignment: .top) { Theme.hairline.frame(height: 1) }
        .background(EscapeToDismiss { dismiss() })
    }

    private var hint: String {
        let move = library == nil ? "" : " · ⌥←/⌥→ move earlier/later"
        switch mode {
        case .story: return "←/→ step · Space pauses\(move) · S / P / G switch"
        case .post: return "←/→ page\(move) · S / P / G switch"
        case .grid:
            return library == nil
                ? "Last posted shows top-left · S / P / G switch"
                : "Last posted shows top-left · ←/→ select\(move) · drag to reorder"
        }
    }
}

// MARK: - Content shared by the sheet and the live panel

/// The three previews of the numbered photos, with reordering wired to the
/// library. The sheet and the side panel both show this.
struct MacPreviewContent: View {
    let title: String
    let library: Library?
    var fixedItems: [CardItem] = []
    let mode: MacPostPreviewView.Mode
    @Binding var currentID: String?
    /// Panel: smaller chrome, stories don't autoplay, nothing grabs focus.
    var compact = false

    private var items: [CardItem] { library?.numberedItems ?? fixedItems }

    var body: some View {
        ZStack {
            Color.black
            if items.isEmpty {
                Text(compact ? "Number photos to see them here" : "No numbered photos")
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding()
            } else {
                switch mode {
                case .story:
                    MacStoryPreview(title: title, items: items, currentID: $currentID,
                                    compact: compact, onMove: move)
                case .post:
                    MacCarouselPostPreview(title: title, items: items, currentID: $currentID,
                                           compact: compact, onMove: move)
                case .grid:
                    MacProfileGridPreview(title: title, items: items, currentID: $currentID,
                                          compact: compact, onMove: move, onMoveTo: moveTo)
                }
            }
        }
    }

    /// Moves a photo one place earlier (-1) or later (+1); the view stays on it.
    private func move(_ id: String, _ delta: Int) {
        guard let library,
              let sequence = MacPreviewLogic.moved(items.map(\.id), id: id, by: delta) else { return }
        library.setPostOrderSequence(sequence)
    }

    /// Moves a photo to the place of the tile it was dropped on.
    private func moveTo(_ id: String, _ index: Int) {
        guard let library,
              let sequence = MacPreviewLogic.moved(items.map(\.id), id: id, to: index) else { return }
        library.setPostOrderSequence(sequence)
    }
}

// MARK: - Shared image loading

/// Large preview image for one item. Shows the cached sharp image at once
/// when there is one; otherwise a thumbnail first, then the sharp image from
/// the preview cache (or the original). Videos show their poster frame.
private struct MacPreviewImage: View {
    let item: CardItem
    var contentMode: ContentMode = .fit
    var maxPixel: Int = 1600
    /// Grid tiles are small: thumbnails are enough there.
    var thumbnailOnly = false
    @State private var image: PlatformImage?

    init(item: CardItem, contentMode: ContentMode = .fit, maxPixel: Int = 1600, thumbnailOnly: Bool = false) {
        self.item = item
        self.contentMode = contentMode
        self.maxPixel = maxPixel
        self.thumbnailOnly = thumbnailOnly
        _image = State(initialValue: thumbnailOnly ? nil : ThumbnailStore.shared.cachedSharp(for: item, maxPixel: maxPixel))
    }

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: item.id) { await load() }
    }

    private func load() async {
        let store = ThumbnailStore.shared
        if thumbnailOnly || item.kind == .video {
            image = await store.thumbnail(for: item, maxPixel: CGFloat(maxPixel))
            return
        }
        if store.cachedSharp(for: item, maxPixel: maxPixel) != nil, image != nil { return }
        async let sharp = store.sharpImage(for: item, maxPixel: maxPixel)
        if image == nil, let thumb = await store.thumbnail(for: item, maxPixel: 640), !Task.isCancelled {
            image = thumb
        }
        if let final = await sharp.image, !Task.isCancelled { image = final }
    }
}

private struct MacAvatar: View {
    let title: String
    var size: CGFloat = 28

    var body: some View {
        Circle()
            .fill(Theme.accent)
            .frame(width: size, height: size)
            .overlay(
                Text(String(title.prefix(1)).uppercased())
                    .font(.system(size: size * 0.45, weight: .bold))
                    .foregroundStyle(.black)
            )
    }
}

/// ⌥← / ⌥→ → move the shown photo earlier / later.
private func optionArrowDelta(_ press: KeyPress) -> Int? {
    guard press.modifiers.contains(.option), !press.modifiers.contains(.command) else { return nil }
    switch press.key {
    case .leftArrow: return -1
    case .rightArrow: return 1
    default: return nil
    }
}

/// Warms the sharp cache for the photos around `index`.
private func prefetchNeighbours(of items: [CardItem], index: Int, maxPixel: Int) {
    let near = MacPreviewLogic.prefetchIndices(current: index, count: items.count).map { items[$0] }
    ThumbnailStore.shared.prefetchSharp(items: near, maxPixel: maxPixel)
}

// MARK: - Story

/// Story: one photo at a time in a 9:16 frame, segmented progress bars,
/// click right/left half (or →/←) to step, Space pauses, auto-advance 5s.
private struct MacStoryPreview: View {
    let title: String
    let items: [CardItem]
    @Binding var currentID: String?
    var compact = false
    let onMove: (String, Int) -> Void

    /// Seconds each photo stays up before advancing (Instagram uses 5).
    private let duration: Double = 5
    @State private var progress: Double = 0
    @State private var paused: Bool
    @FocusState private var focused: Bool

    init(title: String, items: [CardItem], currentID: Binding<String?>, compact: Bool,
         onMove: @escaping (String, Int) -> Void) {
        self.title = title
        self.items = items
        _currentID = currentID
        self.compact = compact
        self.onMove = onMove
        _paused = State(initialValue: compact)
    }

    private var index: Int { MacPreviewLogic.startIndex(ids: items.map(\.id), currentID: currentID) }
    private var pixels: Int { compact ? 900 : 1600 }

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height - 24
            let width = min(geo.size.width - 24, height * 9 / 16)
            ZStack(alignment: .top) {
                if items.indices.contains(index) {
                    MacPreviewImage(item: items[index], contentMode: .fill, maxPixel: pixels)
                        .frame(width: width, height: height)
                        .clipped()
                        .id(items[index].id)
                }
                LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 90)
                    .allowsHitTesting(false)
                VStack(spacing: 10) {
                    progressBars
                    HStack(spacing: 8) {
                        MacAvatar(title: title)
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(verbatim: "\(index + 1)/\(items.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.7))
                        Spacer()
                        // Fixed slot so the header never shifts when pausing.
                        Image(systemName: "pause.fill")
                            .foregroundStyle(.white.opacity(0.8))
                            .opacity(paused ? 1 : 0)
                            .frame(width: 16)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .allowsHitTesting(false)
            }
            .frame(width: width, height: height)
            .background(Color(white: 0.06))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                // Hold ⌥: step and pause keys on the card.
                if !compact {
                    ZStack {
                        ShortcutHintLabel(entry: ShortcutCatalog.previousPhoto)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ShortcutHintLabel(entry: ShortcutCatalog.nextPhoto)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        ShortcutHintLabel(entry: ShortcutCatalog.previewPause)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                    .padding(12)
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { location in
                focused = true
                step(location.x < width / 2 ? -1 : 1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear {
            if currentID == nil || !items.contains(where: { $0.id == currentID }) { currentID = items.first?.id }
            if !compact { focused = true }
        }
        .onKeyPress(phases: .down) { press in
            if let delta = optionArrowDelta(press) {
                if items.indices.contains(index) { onMove(items[index].id, delta) }
                return .handled
            }
            switch press.key {
            case .rightArrow: step(1); return .handled
            case .leftArrow: step(-1); return .handled
            case .space: paused.toggle(); return .handled
            default: return .ignored
            }
        }
        .task(id: currentID) {
            prefetchNeighbours(of: items, index: index, maxPixel: pixels)
            await run()
        }
        .animation(nil, value: currentID)
        .animation(nil, value: progress)
        .animation(nil, value: paused)
    }

    private var progressBars: some View {
        HStack(spacing: 3) {
            ForEach(items.indices, id: \.self) { i in
                GeometryReader { bar in
                    Capsule().fill(.white.opacity(0.35))
                        .overlay(alignment: .leading) {
                            Capsule().fill(.white)
                                .frame(width: bar.size.width * fill(for: i))
                        }
                }
                .frame(height: 2.5)
            }
        }
    }

    private func fill(for i: Int) -> Double {
        i < index ? 1 : (i == index ? progress : 0)
    }

    private func step(_ delta: Int) {
        let next = index + delta
        if next < 0 {
            progress = 0           // restart the first photo
            paused = false
        } else if next >= items.count {
            progress = 1           // stay on the last one, finished
            paused = true
        } else {
            paused = false         // moving on resumes (e.g. after the end)
            currentID = items[next].id
        }
    }

    /// Ticks the current bar forward; advances when it fills.
    private func run() async {
        progress = 0
        let tick = 0.05
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(tick * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if paused { continue }
            progress = min(1, progress + tick / duration)
            if progress >= 1 {
                if index + 1 < items.count { currentID = items[index + 1].id } else { paused = true }
                return
            }
        }
    }
}

// MARK: - Carousel post

/// A feed post with a paged carousel, the way a multi-photo post looks:
/// header, framed photos at the chosen crop, "n/N" badge, page dots.
private struct MacCarouselPostPreview: View {
    let title: String
    let items: [CardItem]
    @Binding var currentID: String?
    var compact = false
    let onMove: (String, Int) -> Void

    enum Crop: String, CaseIterable, Identifiable {
        case portrait = "4:5"
        case square = "1:1"
        case original = "Original"
        var id: String { rawValue }
        var ratio: CGFloat? {
            switch self {
            case .portrait: return 4.0 / 5.0
            case .square: return 1
            case .original: return nil
            }
        }
    }

    @State private var crop: Crop = .portrait
    @FocusState private var focused: Bool

    private var page: Int { MacPreviewLogic.startIndex(ids: items.map(\.id), currentID: currentID) }
    private var pixels: Int { compact ? 900 : 1600 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Spacer()
                    Picker("Crop", selection: $crop) {
                        ForEach(Crop.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 220)
                    Spacer()
                }
                .padding(.vertical, 10)

                HStack(spacing: 10) {
                    MacAvatar(title: title, size: 32)
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Image(systemName: "ellipsis")
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                carousel

                ZStack {
                    HStack(spacing: 16) {
                        Image(systemName: "heart")
                        Image(systemName: "bubble.right")
                        Image(systemName: "paperplane")
                        Spacer()
                        Image(systemName: "bookmark")
                    }
                    .font(.system(size: 19))
                    .foregroundStyle(.white)
                    HStack(spacing: 4) {
                        ForEach(items.indices, id: \.self) { i in
                            Circle()
                                .fill(i == page ? Theme.accent : Color.white.opacity(0.35))
                                .frame(width: 6, height: 6)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Text("Use ←/→ or the arrows on the photo to go through the post in posting order.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                    .opacity(compact ? 0 : 1)
                    .frame(height: compact ? 0 : nil)
            }
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear {
            if currentID == nil || !items.contains(where: { $0.id == currentID }) { currentID = items.first?.id }
            if !compact { focused = true }
        }
        .task(id: currentID) { prefetchNeighbours(of: items, index: page, maxPixel: pixels) }
        .onKeyPress(phases: .down) { press in
            if let delta = optionArrowDelta(press) {
                if items.indices.contains(page) { onMove(items[page].id, delta) }
                return .handled
            }
            switch press.key {
            case .rightArrow: go(1); return .handled
            case .leftArrow: go(-1); return .handled
            default: return .ignored
            }
        }
        .animation(nil, value: currentID)
        .animation(nil, value: crop)
    }

    private var carousel: some View {
        ZStack {
            if items.indices.contains(page) {
                MacPreviewImage(item: items[page], contentMode: crop.ratio == nil ? .fit : .fill, maxPixel: pixels)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .id(items[page].id)
            }
            HStack {
                pageButton("chevron.left", enabled: page > 0) { go(-1) }
                    .shortcutHint(ShortcutCatalog.previousPhoto, alignment: .bottom, outset: 16)
                Spacer()
                pageButton("chevron.right", enabled: page < items.count - 1) { go(1) }
                    .shortcutHint(ShortcutCatalog.nextPhoto, alignment: .bottom, outset: 16)
            }
            .padding(.horizontal, 8)
        }
        .overlay(alignment: .topTrailing) {
            Text(verbatim: "\(page + 1)/\(items.count)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(.black.opacity(0.6), in: Capsule())
                .padding(10)
        }
        .aspectRatio(crop.ratio ?? 4.0 / 5.0, contentMode: .fit)
        .background(Color(white: 0.06))
        .clipped()
    }

    /// Always present (just dimmed at the ends) so nothing shifts.
    private func pageButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: 28, height: 28)
                .background(.white.opacity(0.85), in: Circle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0)
        .disabled(!enabled)
    }

    private func go(_ delta: Int) {
        let next = max(0, min(items.count - 1, page + delta))
        if items.indices.contains(next) { currentID = items[next].id }
    }
}

// MARK: - Profile grid

private struct TileFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// How the photos sit on a profile grid once posted one by one in order:
/// the last one posted lands top-left, so the sequence reads backwards.
/// Click selects a tile; drag one onto another (or ⌥←/⌥→) to reorder.
private struct MacProfileGridPreview: View {
    let title: String
    let items: [CardItem]
    @Binding var currentID: String?
    var compact = false
    let onMove: (String, Int) -> Void
    let onMoveTo: (String, Int) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)
    private let space = "previewGrid"
    @FocusState private var focused: Bool
    @State private var frames: [String: CGRect] = [:]
    @State private var dragID: String?
    @State private var dragPoint: CGPoint = .zero
    @State private var dropTargetID: String?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        MacAvatar(title: title, size: compact ? 40 : 56)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(.headline)
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(verbatim: "\(items.count) posts")
                                .font(.subheadline)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)

                    LazyVGrid(columns: columns, spacing: 2) {
                        ForEach(items.reversed()) { item in
                            tile(item).id(item.id)
                        }
                    }

                    Text("Your profile after posting 1, 2, 3… in order: the last one posted shows top-left.")
                        .font(.footnote)
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 14)
                        .opacity(compact ? 0 : 1)
                        .frame(height: compact ? 0 : nil)
                }
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
                .coordinateSpace(name: space)
                .onPreferenceChange(TileFramesKey.self) { frames = $0 }
                .overlay(alignment: .topLeading) {
                    if let dragID, let item = items.first(where: { $0.id == dragID }) {
                        MacPostNumberBadge(number: item.postOrder ?? 0, size: 13)
                            .scaleEffect(1.2)
                            .offset(x: dragPoint.x + 10, y: dragPoint.y + 10)
                            .allowsHitTesting(false)
                    }
                }
            }
            .onChange(of: currentID) { _, id in
                guard let id, dragID == nil else { return }
                withAnimation(nil) { proxy.scrollTo(id) }
            }
            .onAppear {
                if let currentID { proxy.scrollTo(currentID, anchor: .center) }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear {
            if !compact { focused = true }
        }
        .onKeyPress(phases: .down) { press in
            if let delta = optionArrowDelta(press) {
                if let currentID { onMove(currentID, delta) }
                return .handled
            }
            guard press.modifiers.isEmpty else { return .ignored }
            switch press.key {
            case .leftArrow: select(by: -1); return .handled
            case .rightArrow: select(by: 1); return .handled
            default: return .ignored
            }
        }
    }

    private func select(by delta: Int) {
        let next = MacPreviewLogic.startIndex(ids: items.map(\.id), currentID: currentID) + delta
        if items.indices.contains(next) { currentID = items[next].id }
    }

    private func tile(_ item: CardItem) -> some View {
        Color.clear
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
            .overlay { MacPreviewImage(item: item, contentMode: .fill, maxPixel: 640, thumbnailOnly: true) }
            .clipped()
            .overlay(alignment: .topLeading) {
                MacPostNumberBadge(number: item.postOrder ?? 0, size: compact ? 9 : 11)
                    .padding(4)
            }
            .opacity(dragID == item.id ? 0.4 : 1)
            // Shape, not colour alone: a frame marks the shown / drop tile.
            .overlay {
                if dropTargetID == item.id && dragID != item.id {
                    Rectangle().strokeBorder(Color.white, lineWidth: 3)
                } else if currentID == item.id {
                    Rectangle().strokeBorder(Theme.accent, lineWidth: 3)
                }
            }
            .background(GeometryReader { geo in
                Color.clear.preference(key: TileFramesKey.self,
                                       value: [item.id: geo.frame(in: .named(space))])
            })
            .contentShape(Rectangle())
            .onTapGesture {
                currentID = item.id
                focused = true
            }
            .gesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .named(space))
                    .onChanged { value in
                        if dragID == nil {
                            dragID = item.id
                            currentID = item.id
                            focused = true
                        }
                        dragPoint = value.location
                        dropTargetID = frames.first { $0.value.contains(value.location) }?.key
                    }
                    .onEnded { value in
                        let target = frames.first { $0.value.contains(value.location) }?.key
                        if let target, target != item.id,
                           let index = items.firstIndex(where: { $0.id == target }) {
                            onMoveTo(item.id, index)
                        }
                        dragID = nil
                        dropTargetID = nil
                    }
            )
    }
}
