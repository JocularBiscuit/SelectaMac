import SwiftUI
import AppKit

/// Picking photos from a folder/SD card or Photos album to add to a project
/// — the Mac equivalent of iOS' SourceSelectBar + gallery-select grid.
/// Click toggles selection, ⇧-click selects the range from the last click
/// (or the end of the last drag), ⌘A selects every photo shown, and dragging across photos paints a run in (or out, when the drag starts
/// on a selected photo).
struct MacPickingView: View {
    @Bindable var library: Library

    /// Anchor for ⇧-click: the last clicked photo or where the last drag ended.
    @State private var anchorID: String?
    @FocusState private var isFocused: Bool
    @State private var gridWidth: CGFloat = 0
    @State private var dragSelection: MacDragSelection?

    private var items: [CardItem] { library.filteredItems }
    private var count: Int { library.selection.count }
    private var metrics: MacGridMetrics { MacGridMetrics(width: gridWidth) }
    private let gridSpace = "pickGrid"

    var body: some View {
        Group {
            if library.items.isEmpty {
                ContentUnavailableView("This folder is empty", systemImage: "photo.on.rectangle.angled")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    filterBar
                    content
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomBar
        }
        .animation(nil, value: library.selection)
    }

    @ViewBuilder
    private var content: some View {
        if items.isEmpty, let progress = library.rawScanProgress {
            rawScanView(progress)
        } else if items.isEmpty {
            VStack(spacing: 12) {
                Text("No photos match the filter")
                    .font(.headline)
                    .foregroundStyle(Theme.textPrimary)
                Button("Show All") {
                    library.galleryMediaFilter = .all
                    library.galleryRawFilter = .all
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            grid
                .overlay(alignment: .bottom) {
                    if let progress = library.rawScanProgress {
                        rawScanPill(progress)
                    }
                }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [MacGridMetrics.gridItem], spacing: MacGridMetrics.spacing) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    MacPickCell(item: item, isSelected: library.selection.contains(item.id))
                        .onTapGesture { handleClick(index: index) }
                        .task(id: item.id) {
                            library.checkRawFlagIfNeeded(itemID: item.id)
                        }
                }
            }
            .padding(MacGridMetrics.padding)
            .coordinateSpace(name: gridSpace)
            .background(MacWidthReader(width: $gridWidth))
            .simultaneousGesture(dragSelectGesture)
        }
        // Focusable so ⌘A reaches the picker even when the Edit menu's
        // Select All is not routed here (nothing else in it takes focus).
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .onKeyPress(phases: .down) { press in
            guard press.modifiers.contains(.command), press.characters == "a" else { return .ignored }
            selectAll()
            return .handled
        }
        .onCommand(#selector(NSResponder.selectAll(_:)), perform: selectAll)
    }

    // MARK: Selection

    private func handleClick(index: Int) {
        guard items.indices.contains(index) else { return }
        let id = items[index].id
        isFocused = true
        if NSEvent.modifierFlags.contains(.shift) {
            // Inclusive run from the anchor to here, always selected.
            library.selection.formUnion(MacRangeSelection.ids(from: anchorID, to: id, in: items.map(\.id)))
        } else if library.selection.contains(id) {
            library.selection.remove(id)
        } else {
            library.selection.insert(id)
        }
        anchorID = id
    }

    /// ⌘A: every photo the current filters show (a RAW+JPEG pair is one shot).
    private func selectAll() {
        library.selection = Set(items.map(\.id))
    }

    /// Drag across photos: the run from the first to the current photo is
    /// selected, or deselected when the drag started on a selected one.
    private var dragSelectGesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(gridSpace))
            .onChanged { value in
                guard let current = metrics.index(at: value.location, count: items.count) else { return }
                if dragSelection == nil {
                    guard let start = metrics.index(at: value.startLocation, count: items.count) else { return }
                    dragSelection = MacDragSelection(
                        start: start,
                        base: library.selection,
                        adding: !library.selection.contains(items[start].id)
                    )
                }
                guard let drag = dragSelection else { return }
                let next = drag.selection(to: current, in: items)
                if next != library.selection { library.selection = next }
                anchorID = items[current].id
            }
            .onEnded { _ in dragSelection = nil }
    }

    // MARK: Bars

    private var filterBar: some View {
        HStack(spacing: 6) {
            mediaChip("All", filter: .all)
            mediaChip("Photos", filter: .photosOnly)
            mediaChip("Videos", filter: .videosOnly)
            Theme.hairline.frame(width: 1, height: 18).padding(.horizontal, 2)
            rawChip("All", filter: .all)
            rawChip("RAW", filter: .rawOnly)
            rawChip("Normal", filter: .normalOnly)
            Spacer(minLength: 0)
            Picker("Order", selection: $library.gallerySort) {
                ForEach(Library.GallerySort.allCases, id: \.self) { sort in
                    Label(sort.rawValue, systemImage: sort == .recentlyAdded ? "clock.arrow.circlepath" : "calendar")
                        .tag(sort)
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("Order: \(library.gallerySort.rawValue)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
    }

    private func mediaChip(_ title: String, filter: Library.GalleryMediaFilter) -> some View {
        let active = library.galleryMediaFilter == filter
        return Button(title) { library.galleryMediaFilter = filter }
            .buttonStyle(.plain)
            .font(.caption.weight(.semibold))
            .foregroundStyle(active ? Color.black : Theme.textSecondary)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(active ? Theme.accent : Theme.surfaceElevated, in: Capsule())
    }

    private func rawChip(_ title: String, filter: Library.GalleryRawFilter) -> some View {
        let active = library.galleryRawFilter == filter
        return Button(title) { library.galleryRawFilter = filter }
            .buttonStyle(.plain)
            .font(.caption.weight(.semibold))
            .foregroundStyle(active ? Color.black : Theme.textSecondary)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(active ? Theme.rawBadge : Theme.surfaceElevated, in: Capsule())
    }

    private func rawScanView(_ progress: (done: Int, total: Int)) -> some View {
        VStack(spacing: 12) {
            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                .frame(width: 180)
            Text("Checking for RAW…")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            Text(verbatim: "\(progress.done) of \(progress.total)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Small "still checking" note over the grid while matches fill in.
    private func rawScanPill(_ progress: (done: Int, total: Int)) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(verbatim: "Checking for RAW… \(progress.done) of \(progress.total)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Theme.surfaceElevated, in: Capsule())
        .padding(.bottom, 10)
        .allowsHitTesting(false)
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button("Back") { library.cancelPicking() }

            Text(count == 0 ? "Click or drag across photos to select · ⇧-click for a range" : "\(count) selected")
                .foregroundStyle(count == 0 ? Theme.textSecondary : Theme.textPrimary)
                .monospacedDigit()

            Spacer()

            if count > 0 {
                Button("Deselect") { library.selection.removeAll() }
            }

            if let target = library.targetProject {
                Button("Add \(count) to “\(target.name)”") {
                    Task {
                        await library.addSelectionToProject(target)
                        library.openProject(target)
                    }
                }
                .disabled(count == 0)
                .keyboardShortcut(.return, modifiers: [])
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.surface)
    }
}

private struct MacPickCell: View {
    let item: CardItem
    let isSelected: Bool

    @State private var image: PlatformImage?

    var body: some View {
        // Same structure as MacThumbCell: the square base sets the size and
        // the filled photo is an overlay clipped to it, so cells never
        // overlap and the drag-select maths match what is on screen.
        Rectangle()
            .fill(Theme.cell)
            .frame(minWidth: 0, maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
            .overlay { imageLayer }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(isSelected ? Theme.accent : Theme.textSecondary)
                    .padding(5)
                    .allowsHitTesting(false)
            }
        .overlay(alignment: .topLeading) { typeBadge }
        .overlay(
            Rectangle().strokeBorder(isSelected ? Theme.accent : Theme.hairline, lineWidth: isSelected ? 2 : 1)
        )
        .contentShape(Rectangle())
        .animation(nil, value: isSelected)
        .task(id: item.id) {
            image = await ThumbnailStore.shared.thumbnail(for: item, maxPixel: 400)
        }
    }

    @ViewBuilder
    private var imageLayer: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
        } else if item.kind == .video {
            Image(systemName: "video.fill").foregroundStyle(Theme.textTertiary)
        } else {
            Image(systemName: "photo").foregroundStyle(Theme.textTertiary)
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
}
