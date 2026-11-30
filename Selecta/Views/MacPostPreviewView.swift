import SwiftUI

/// Rehearse a posting order the way people will see it: as a story you
/// click through, a carousel post you page, or the profile grid after
/// posting one by one. Purely a preview, nothing is posted or changed.
struct MacPostPreviewView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case story = "Story"
        case post = "Post"
        case grid = "Grid"
        var id: String { rawValue }
    }

    let title: String
    let items: [CardItem]
    @State var mode: Mode = .story

    @Environment(\.dismiss) private var dismiss
    /// Holds focus when the shown mode has no focusable view of its own
    /// (the grid), so S / P / G still switch modes.
    @FocusState private var containerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if items.isEmpty {
                    Text("No numbered photos")
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    switch mode {
                    case .story: MacStoryPreview(title: title, items: items)
                    case .post: MacCarouselPostPreview(title: title, items: items)
                    case .grid: MacProfileGridPreview(title: title, items: items)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            bottomBar
        }
        .focusable()
        .focusEffectDisabled()
        .focused($containerFocused)
        .onAppear { if mode == .grid { containerFocused = true } }
        .onChange(of: mode) { _, mode in if mode == .grid { containerFocused = true } }
        // The story and post views handle ←/→/Space first and pass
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
        .frame(minWidth: 620, idealWidth: 720, minHeight: 680, idealHeight: 820)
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
            Text(hint)
                .font(.caption)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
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
        switch mode {
        case .story: return "Click right/left or ←/→ to step · Space pauses · S / P / G switch"
        case .post: return "←/→ to page · S / P / G switch"
        case .grid: return "Last posted shows top-left · S / P / G switch"
        }
    }
}

// MARK: - Shared image loading

/// Large preview image for one item (decoded off the main thread, cached
/// by ThumbnailStore). Videos show their poster frame.
private struct MacPreviewImage: View {
    let item: CardItem
    var contentMode: ContentMode = .fit
    var maxPixel: CGFloat = 1600
    @State private var image: PlatformImage?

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
        .task(id: item.id) {
            image = await ThumbnailStore.shared.thumbnail(for: item, maxPixel: maxPixel)
        }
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

// MARK: - Story

/// Story: one photo at a time in a 9:16 frame, segmented progress bars,
/// click right/left half (or →/←) to step, Space pauses, auto-advance 5s.
private struct MacStoryPreview: View {
    let title: String
    let items: [CardItem]

    /// Seconds each photo stays up before advancing (Instagram uses 5).
    private let duration: Double = 5
    @State private var index = 0
    @State private var progress: Double = 0
    @State private var paused = false
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height - 24
            let width = min(geo.size.width - 24, height * 9 / 16)
            ZStack(alignment: .top) {
                if items.indices.contains(index) {
                    MacPreviewImage(item: items[index], contentMode: .fill)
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
        .onAppear { focused = true }
        .onKeyPress(phases: .down) { press in
            switch press.key {
            case .rightArrow: step(1); return .handled
            case .leftArrow: step(-1); return .handled
            case .space: paused.toggle(); return .handled
            default: return .ignored
            }
        }
        .task(id: index) { await run() }
        .animation(nil, value: index)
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
            index = next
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
                if index + 1 < items.count { index += 1 } else { paused = true }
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

    @State private var page = 0
    @State private var crop: Crop = .portrait
    @FocusState private var focused: Bool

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
            }
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(phases: .down) { press in
            switch press.key {
            case .rightArrow: go(1); return .handled
            case .leftArrow: go(-1); return .handled
            default: return .ignored
            }
        }
        .animation(nil, value: page)
        .animation(nil, value: crop)
    }

    private var carousel: some View {
        ZStack {
            if items.indices.contains(page) {
                MacPreviewImage(item: items[page], contentMode: crop.ratio == nil ? .fit : .fill)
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
        page = max(0, min(items.count - 1, page + delta))
    }
}

// MARK: - Profile grid

/// How the photos sit on a profile grid once posted one by one in order:
/// the last one posted lands top-left, so the sequence reads backwards.
private struct MacProfileGridPreview: View {
    let title: String
    let items: [CardItem]

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    MacAvatar(title: title, size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(verbatim: "\(items.count) posts")
                            .font(.subheadline)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)

                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(items.reversed()) { item in
                        Color.clear
                            .aspectRatio(3.0 / 4.0, contentMode: .fit)
                            .overlay { MacPreviewImage(item: item, contentMode: .fill, maxPixel: 600) }
                            .clipped()
                            .overlay(alignment: .topLeading) {
                                MacPostNumberBadge(number: item.postOrder ?? 0, size: 11)
                                    .padding(4)
                            }
                    }
                }

                Text("Your profile after posting 1, 2, 3… in order: the last one posted shows top-left.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
            }
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
    }
}
