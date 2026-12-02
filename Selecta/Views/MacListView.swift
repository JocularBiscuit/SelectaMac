import SwiftUI
import AppKit

/// The project as a list, like Adobe Bridge's List view: one row per photo
/// with sortable columns, and a large preview of the current photo on the
/// right behind a draggable divider.
///
/// Selection is `library.selection`, exactly as in the grid, so the menu
/// bar, batch bar and context menus work on the list unchanged. Keys: arrows
/// move (⇧ extends), 0–5 / P / X / U / 6–9 mark the selected rows, Return
/// or Space open the loupe, G goes back to the grid.
struct MacListView: View {
    @Bindable var library: Library
    let actions: MacProjectActions
    /// False while the loupe covers the list (focus returns when it closes).
    var isActive: Bool = true
    /// Take keyboard focus as soon as the list appears (false while the
    /// sidebar is being driven with the keyboard).
    var autofocus: Bool = true
    /// Each new value moves keyboard focus into the list.
    var focusRequest: Int = 0
    /// Opens the loupe on a photo, stepping through `order` (the list's
    /// current row order).
    var onOpenLoupe: (_ id: String, _ order: [String]) -> Void

    @FocusState private var isFocused: Bool
    /// The row the keyboard is on: the current photo, `library.cursorID`,
    /// shared with the grid and the loupe.
    private var focusedID: String? {
        get { library.cursorID }
        nonmutating set { library.cursorID = newValue }
    }
    /// Anchor for ⇧-click / ⇧-arrow ranges.
    @State private var anchorID: String?
    /// Sort by a column the Library can't sort by (nil = Library's sort).
    @State private var localSort: MacListLocalSort?
    /// Width of the preview pane, remembered across launches.
    @AppStorage(SettingsKeys.listPreviewWidth) private var storedPreviewWidth = Double(MacListSplit.defaultPreviewWidth)
    /// Preview width when the divider drag began (nil = not dragging).
    @State private var dividerDragStart: CGFloat?
    /// Row whose mouse press is being handled (nil = no press).
    @State private var pressedID: String?
    /// Sorted by Number: rows being dragged to a new posting place.
    @State private var reorderDrag: MacReorderDrag?
    /// ⌥-press on a row: dragging copies the selected originals out.
    @State private var dragOut: MacDragOut?
    @State private var meta = MacListMetaCache()

    static let rowHeight: CGFloat = 44
    static let thumbSize: CGFloat = 34
    /// Row thumbnails at the real pixel size of the 34 pt square.
    static var thumbPixels: CGFloat { CGFloat(ImageSizing.thumbBucket(points: thumbSize, scale: ImageSizing.currentScale)) }

    private var rows: [CardItem] {
        let base = library.filteredItems
        // The Numbered tab is always the posting order, column sorts aside.
        guard let localSort, library.projectFolder != .numbered else { return base }
        return MacListSort.sorted(base, by: localSort.column, ascending: localSort.ascending,
                                  pixelSizes: meta.pixelSizes)
    }

    var body: some View {
        let rows = self.rows
        VStack(spacing: 0) {
            MacProjectHeader(library: library, actions: actions)
            // The panes get exact widths from the space they are given, so
            // the columns are fitted to the real list width (never to the
            // list's own content, which made rows overflow both edges).
            GeometryReader { geo in
                let total = geo.size.width
                let previewWidth = MacListSplit.previewWidth(stored: CGFloat(storedPreviewWidth), total: total)
                let listWidth = max(0, total - previewWidth - MacListSplit.dividerWidth)
                HStack(spacing: 0) {
                    listPane(rows: rows, layout: MacListColumnLayout(paneWidth: listWidth))
                        .frame(width: listWidth)
                        .clipped()
                    splitDivider(previewWidth: previewWidth, total: total)
                    MacListPreview(item: previewItem(in: rows), meta: meta)
                        .frame(width: previewWidth)
                        .clipped()
                }
                .frame(width: total, height: geo.size.height, alignment: .leading)
            }
            MacProjectFooter(
                library: library,
                actions: actions,
                count: rows.count,
                hint: localSort == nil && actions.canReorderByDrag
                    ? "Drag rows to reorder · N add / remove number · ⌥-drag to copy out · ⌘C copy · Arrows move · 0–5 rate · P pick · X reject · Return to view · G grid"
                    : "⌥-drag to copy out · ⌘C copy · Arrows move · ⇧/⌘-click for more · N add / remove number · 0–5 rate · P pick · X reject · Return to view · G grid"
            )
        }
        .animation(nil, value: library.selection)
        .onChange(of: library.sortKey) { _, _ in localSort = nil }
        .onChange(of: library.sortAscending) { _, _ in localSort = nil }
        .onChange(of: isActive) { _, active in if active { MacContentFocus.claim($isFocused) } }
        .onChange(of: focusRequest) { _, _ in MacContentFocus.claim($isFocused) }
    }

    // MARK: List pane

    private func listPane(rows: [CardItem], layout: MacListColumnLayout) -> some View {
        VStack(spacing: 0) {
            headerRow(layout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface)
                .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { item in
                            row(item, rows: rows, layout: layout)
                                .id(item.id)
                        }
                    }
                    .frame(width: layout.contentWidth)
                    .overlay(alignment: .topLeading) { insertionLine }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: focusedID) { _, id in
                    guard let id else { return }
                    withAnimation(nil) { proxy.scrollTo(id, anchor: nil) }
                }
            }
        }
        .background(Theme.bg)
        .overlay { MacNumberedEmptyState(library: library, isEmpty: rows.isEmpty) }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .copiesOriginals { copyItems(in: rows) }
        .copyOutBadge()
        .onAppear { if autofocus { MacContentFocus.claim($isFocused) } }
        // Arrows also take the held key's repeats, other keys only the
        // first press.
        .onKeyPress(phases: MacKeyNavigation.phases) { press in
            guard MacKeyNavigation.accepts(press.key, phase: press.phase) else { return .ignored }
            return handleKey(press)
        }
    }

    /// What ⌘C copies: the selected rows in list order, else the keyboard row.
    private func copyItems(in rows: [CardItem]) -> [CardItem] {
        if library.selection.isEmpty {
            return rows.first { $0.id == focusedID }.map { [$0] } ?? []
        }
        return rows.filter { library.selection.contains($0.id) }
    }

    // MARK: Divider

    /// Hairline between list and preview with a wider grab area; dragging it
    /// sets the preview width, which is remembered.
    private func splitDivider(previewWidth: CGFloat, total: CGFloat) -> some View {
        Theme.hairline
            .frame(width: MacListSplit.dividerWidth)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = dividerDragStart ?? previewWidth
                                if dividerDragStart == nil { dividerDragStart = start }
                                let next = MacListSplit.previewWidth(stored: start - value.translation.width, total: total)
                                storedPreviewWidth = Double(next.rounded())
                            }
                            .onEnded { _ in dividerDragStart = nil }
                    )
            }
            .zIndex(1)
    }

    // MARK: Header

    private func headerRow(_ layout: MacListColumnLayout) -> some View {
        let active = activeSort
        return HStack(spacing: 0) {
            ForEach(layout.columns) { column in
                Button {
                    sortClicked(column)
                } label: {
                    HStack(spacing: 3) {
                        if column == .name {
                            // Lines the title up with the file names.
                            Color.clear.frame(width: Self.thumbSize + 8, height: 1)
                        }
                        Text(column.title)
                            .lineLimit(1)
                        // Always laid out, only shown when active: the
                        // titles never shift when the sort changes.
                        Image(systemName: active?.ascending == false ? "chevron.down" : "chevron.up")
                            .font(.system(size: 8, weight: .bold))
                            .opacity(active?.column == column ? 1 : 0)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(active?.column == column ? Theme.textPrimary : Theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: alignment(column))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(width: layout.width(of: column))
                .clipped()
                .help(column.librarySortKey == nil ? "Sort by \(column.title)" : "Sort by \(column.title) (also in View ▸ Sort Photos By)")
            }
        }
        .padding(.horizontal, MacListColumn.rowPadding / 2)
        .frame(width: layout.contentWidth, height: 26, alignment: .leading)
        .animation(nil, value: active)
    }

    /// The column whose sort is showing, and its direction.
    private var activeSort: MacListLocalSort? {
        if let localSort { return localSort }
        guard let column = MacListColumn.allCases.first(where: { $0.librarySortKey == library.sortKey }) else { return nil }
        return MacListLocalSort(column: column, ascending: library.sortAscending)
    }

    private func sortClicked(_ column: MacListColumn) {
        switch MacListSortChange.forClick(on: column, local: localSort, sortKey: library.sortKey) {
        case .toggleLibraryDirection:
            actions.toggleSortDirection()
        case .library(let key):
            localSort = nil
            actions.setSort(key)
        case .local(let sort):
            localSort = sort
        }
        isFocused = true
    }

    private func alignment(_ column: MacListColumn) -> Alignment {
        if column.isTrailing { return .trailing }
        if column.isCentered { return .center }
        return .leading
    }

    // MARK: Rows

    private func row(_ item: CardItem, rows: [CardItem], layout: MacListColumnLayout) -> some View {
        let selected = library.selection.contains(item.id)
        let entry = meta.entries[item.id]
        return HStack(spacing: 0) {
            ForEach(layout.columns) { column in
                cell(column, item: item, entry: entry)
                    .frame(width: layout.width(of: column), alignment: alignment(column))
                    .clipped()
            }
        }
        .padding(.horizontal, MacListColumn.rowPadding / 2)
        .frame(width: layout.contentWidth, height: Self.rowHeight, alignment: .leading)
        .background {
            // The row's click target sits behind the cells: plain cells let
            // clicks through, the rating / label / flag controls keep theirs.
            Rectangle()
                .fill(rowFill(selected: selected, focused: item.id == focusedID))
                .contentShape(Rectangle())
                .gesture(pressGesture(item.id, rows: rows))
        }
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1).allowsHitTesting(false) }
        .opacity(item.flag == .reject ? 0.45 : 1)
        .contextMenu { contextMenu(for: item, rows: rows) }
        .task(id: item.id) { await meta.load(item) }
        .task(id: item.id) { library.checkRawFlagIfNeeded(itemID: item.id) }
        // Marks change instantly, never animated.
        .animation(nil, value: item.rating)
        .animation(nil, value: item.flag)
        .animation(nil, value: item.label)
        .animation(nil, value: item.postOrder)
        .animation(nil, value: selected)
    }

    private func rowFill(selected: Bool, focused: Bool) -> Color {
        if selected { return Theme.accent.opacity(focused ? 0.32 : 0.22) }
        return Color.clear
    }

    @ViewBuilder
    private func cell(_ column: MacListColumn, item: CardItem, entry: MacListMetaCache.Entry?) -> some View {
        switch column {
        case .name:
            HStack(spacing: 8) {
                MacListThumb(item: item)
                Text(MacListFormat.fileName(for: item, originalFilename: entry?.originalFilename))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(Theme.textPrimary)
            }
            .font(.callout)
            .allowsHitTesting(false)
        case .date:
            passiveText(MacListFormat.date(item.fileDate))
        case .size:
            passiveText(MacListFormat.size(item.totalSize))
        case .type:
            passiveText(MacListFormat.typeLabel(for: item, originalFilename: entry?.originalFilename))
        case .rating:
            MacListRatingControl(rating: item.rating) { stars in
                library.batchSetRating(stars, ids: Set(actions.targetIDs(for: item.id)))
            }
        case .label:
            MacListLabelControl(label: item.label) { label in
                library.batchSetLabel(label, ids: Set(actions.targetIDs(for: item.id)))
            }
        case .flag:
            MacListFlagControl(flag: item.flag) { flag in
                library.batchToggleFlag(flag, ids: Set(actions.targetIDs(for: item.id)))
            }
        case .number:
            passiveText(item.postOrder.map { String($0) } ?? "", primary: true)
        case .camera:
            passiveText(item.camera ?? entry?.camera ?? "–")
        case .resolution:
            passiveText(MacListFormat.resolution(entry?.pixelSize))
        }
    }

    private func passiveText(_ text: String, primary: Bool = false) -> some View {
        Text(verbatim: text)
            .font(.callout.monospacedDigit())
            .foregroundStyle(primary ? Theme.textPrimary : Theme.textSecondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 4)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private func contextMenu(for item: CardItem, rows: [CardItem]) -> some View {
        let ids = actions.targetIDs(for: item.id)
        let idSet = Set(ids)
        Button("Open") { onOpenLoupe(item.id, rows.map(\.id)) }
        Divider()
        Button("Pick") { library.batchToggleFlag(.pick, ids: idSet) }
        Button("Reject") { library.batchToggleFlag(.reject, ids: idSet) }
        Button("Unflag") { library.batchSetFlag(.none, ids: idSet) }
        Menu("Rating") {
            ForEach(0...5, id: \.self) { n in
                Button(n == 0 ? "No Rating" : String(repeating: "★", count: n)) {
                    library.batchSetRating(n, ids: idSet)
                }
            }
        }
        if library.openedProject != nil {
            Divider()
            MacPostOrderMenuItems(actions: actions, ids: ids)
            Divider()
            Button(ids.count == 1 ? "Remove from Project…" : "Remove \(ids.count) from Project…") {
                actions.requestRemove(ids: idSet)
            }
        }
    }

    // MARK: Preview

    /// The photo the preview shows: the keyboard row when it is selected,
    /// else the anchor, else the first selected row; nothing without a
    /// selection.
    private func previewItem(in rows: [CardItem]) -> CardItem? {
        guard !library.selection.isEmpty else { return nil }
        for id in [focusedID, anchorID].compactMap({ $0 }) where library.selection.contains(id) {
            if let item = rows.first(where: { $0.id == id }) { return item }
        }
        return rows.first { library.selection.contains($0.id) }
    }

    // MARK: Mouse

    /// Acts on mouse-down (like the grid), so the selection and the target
    /// of the next key change at once; a double-click opens the loupe.
    private func pressGesture(_ id: String, rows: [CardItem]) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                // A mouse-down always starts a new press (see the grid): a
                // stale one whose mouse-up got lost must not swallow it.
                if NSApp.currentEvent?.type == .leftMouseDown {
                    pressedID = nil
                    reorderDrag = nil
                    dragOut = nil
                }
                if pressedID == nil {
                    pressedID = id
                    beginPress(id, rows: rows)
                }
                if var out = dragOut {
                    if !out.started, !MacGridClick.isClick(translation: value.translation) {
                        out.started = true
                        dragOut = out
                        let picked = rows.filter { library.selection.contains($0.id) }
                        if !CopyOutDragSource.begin(items: picked, onEnd: { pressedID = nil; dragOut = nil }) {
                            dragOut = nil
                        }
                    }
                    return
                }
                guard var drag = reorderDrag, let index = rows.firstIndex(where: { $0.id == id }) else { return }
                if !drag.isDragging, !MacGridClick.isClick(translation: value.translation) { drag.isDragging = true }
                if drag.isDragging {
                    // Rows are all the same height, so the gap follows from
                    // the pointer's distance to the pressed row.
                    let y = CGFloat(index) * Self.rowHeight + value.location.y
                    let gap = max(0, min(rows.count, Int((y / Self.rowHeight).rounded())))
                    drag.insertion = MacGridInsertion(index: gap, x: 0, y: CGFloat(gap) * Self.rowHeight)
                }
                reorderDrag = drag
            }
            .onEnded { _ in
                defer {
                    pressedID = nil
                    reorderDrag = nil
                    dragOut = nil
                }
                if let out = dragOut {
                    if !out.started, library.selection != [out.pressedID] { library.selection = [out.pressedID] }
                    return
                }
                guard let drag = reorderDrag else { return }
                if drag.isDragging, let insertion = drag.insertion {
                    actions.reorder(moving: drag.moving, toGap: insertion.index, displayed: rows.map(\.id))
                } else if !drag.isDragging, library.selection != [drag.pressedID] {
                    library.selection = [drag.pressedID]
                }
            }
    }

    /// Insertion line while dragging rows to a new posting position.
    @ViewBuilder
    private var insertionLine: some View {
        if let drag = reorderDrag, drag.isDragging, let insertion = drag.insertion {
            Rectangle()
                .fill(Theme.accent)
                .frame(height: 2)
                .offset(y: insertion.y - 1)
                .allowsHitTesting(false)
        }
    }

    private func beginPress(_ id: String, rows: [CardItem]) {
        isFocused = true
        let ids = rows.map(\.id)
        guard let index = ids.firstIndex(of: id) else { return }
        let modifiers = NSEvent.modifierFlags
        // ⌥ + drag copies the originals out (wins over reorder).
        if modifiers.contains(.option), !modifiers.contains(.shift), !modifiers.contains(.command) {
            if !library.selection.contains(id) { library.selection = [id] }
            focusedID = id
            anchorID = id
            dragOut = MacDragOut(pressedID: id)
            return
        }
        // Sorted by Number (the Library's sort, not a column of the list's
        // own): a plain press may start a drag that re-numbers. Pressing a
        // selected row keeps the selection, so all of it can be dragged.
        if localSort == nil, actions.canReorderByDrag,
           !modifiers.contains(.shift), !modifiers.contains(.command) {
            if !library.selection.contains(id) { library.selection = [id] }
            focusedID = id
            anchorID = id
            reorderDrag = MacReorderDrag(pressedID: id, moving: ids.filter { library.selection.contains($0) })
            if Self.currentClickCount >= 2 { onOpenLoupe(id, ids) }
            return
        }
        let press = MacGridClick.press(
            at: index,
            in: ids,
            selection: library.selection,
            anchorID: anchorID,
            shift: modifiers.contains(.shift),
            command: modifiers.contains(.command),
            clickCount: Self.currentClickCount
        )
        if press.selection != library.selection { library.selection = press.selection }
        focusedID = id
        if !modifiers.contains(.shift) { anchorID = id }
        if press.opensLoupe { onOpenLoupe(id, ids) }
    }

    private static var currentClickCount: Int {
        guard let event = NSApp.currentEvent,
              [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) else { return 1 }
        return event.clickCount
    }

    // MARK: Keyboard

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let rows = self.rows
        // Keyboard numbering: N, ⇧N and ⌥←/→/↑/↓ (the list has no numbering
        // mode, so no typed digits here).
        if let numberKey = MacNumberKeys.action(
            key: press.key, characters: press.characters, modifiers: press.modifiers,
            isNumbering: false, isList: true),
           handleNumberKey(numberKey, rows: rows) {
            return .handled
        }
        switch press.key {
        case .upArrow, .downArrow, .leftArrow, .rightArrow:
            // ←/→ step through the rows like ↑/↓, so the preview changes.
            move(key: press.key, shift: press.modifiers.contains(.shift), rows: rows)
            return .handled
        case .return, .space:
            // Always the current photo (the keyboard row), never the first
            // selected row or the shift-click anchor.
            guard let id = keyboardID(in: rows) else { return .ignored }
            onOpenLoupe(id, rows.map(\.id))
            return .handled
        case .escape:
            guard !library.selection.isEmpty else { return .ignored }
            library.selection.removeAll()
            return .handled
        case .delete, .deleteForward:
            // ⌘⌫ = Remove from Project (asks first), as in the grid.
            guard press.modifiers.contains(.command), library.openedProject != nil else { return .ignored }
            let ids = library.selection.isEmpty ? keyboardID(in: rows).map { Set([$0]) } ?? [] : library.selection
            actions.requestRemove(ids: ids)
            return .handled
        default:
            break
        }
        if press.modifiers.contains(.command), press.characters == "a" {
            library.selection = Set(rows.map(\.id))
            return .handled
        }
        guard press.modifiers.isEmpty else { return .ignored }
        if press.characters.lowercased() == "g" {
            actions.setLayout(.grid)
            return .handled
        }
        if let key = MacPhotoKey.action(for: press.characters) {
            let ids = library.selection.isEmpty ? keyboardID(in: rows).map { Set([$0]) } ?? [] : library.selection
            key.apply(to: ids, in: library)
            return .handled
        }
        return .ignored
    }

    /// The current photo among the rows: the cursor if it is still listed,
    /// else the last selected row, else the first row.
    private func keyboardID(in rows: [CardItem]) -> String? {
        MacCursor.current(cursor: focusedID, in: rows.map(\.id), selection: library.orderedSelection)
    }

    /// Runs a numbering key on the current row. False = nothing to act on.
    private func handleNumberKey(_ key: MacNumberKeyAction, rows: [CardItem]) -> Bool {
        guard actions.isInProject else { return false }
        switch key {
        case .toggleCurrent:
            guard let id = keyboardID(in: rows) else { return false }
            actions.toggleNumber(id: id)
        case .numberSelection:
            guard !library.selection.isEmpty else { return false }
            actions.numberSelectionInOrder()
        case .move(let delta):
            guard let id = keyboardID(in: rows) else { return false }
            actions.moveNumber(id: id, by: delta)
        case .digit:
            return false
        }
        return true
    }

    /// ↑/↓ (and ←/→): with nothing selected the first press selects the
    /// keyboard row; after that it moves one row (⇧ extends the range from
    /// the anchor), stopping at the first and last row.
    private func move(key: KeyEquivalent, shift: Bool, rows: [CardItem]) {
        let ids = rows.map(\.id)
        let current = keyboardID(in: rows).flatMap { ids.firstIndex(of: $0) } ?? 0
        guard let stepped = MacKeyNavigation.listIndex(from: current, key: key, count: ids.count) else { return }
        let next = library.selection.isEmpty ? current : stepped
        let id = ids[next]
        focusedID = id
        if shift {
            library.selection = Set(MacRangeSelection.ids(from: anchorID ?? id, to: id, in: ids))
        } else {
            anchorID = id
            library.selection = [id]
        }
    }
}

// MARK: - Row pieces

/// Small square thumbnail at the start of a row.
private struct MacListThumb: View {
    let item: CardItem
    @State private var image: PlatformImage?

    var body: some View {
        Rectangle()
            .fill(Theme.cell)
            .frame(width: MacListView.thumbSize, height: MacListView.thumbSize)
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().interpolation(.high).antialiased(true).scaledToFill()
                } else {
                    Image(systemName: item.kind == .video ? "video.fill" : "photo")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .clipped()
            .overlay { Rectangle().strokeBorder(Theme.hairline, lineWidth: 1) }
            .task(id: item.id) {
                image = ThumbnailStore.shared.cachedPreview(for: item)
                if let thumb = await ThumbnailStore.shared.thumbnail(for: item, maxPixel: MacListView.thumbPixels) {
                    image = thumb
                }
            }
    }
}

/// Five stars; clicking star n sets n, clicking the current rating clears it.
private struct MacListRatingControl: View {
    let rating: Int
    let onSet: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { n in
                Button {
                    onSet(n == rating ? 0 : n)
                } label: {
                    Image(systemName: n <= rating ? "star.fill" : "star")
                        .font(.system(size: 10))
                        .foregroundStyle(n <= rating ? Theme.star : Theme.textTertiary.opacity(0.6))
                        .frame(width: 13, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(n == rating ? "Clear rating" : "Rate \(n)")
            }
        }
        .padding(.horizontal, 4)
    }
}

/// Colour label dot with a menu to set or clear it.
private struct MacListLabelControl: View {
    let label: ColorLabel?
    let onSet: (ColorLabel?) -> Void

    var body: some View {
        Menu {
            ForEach(ColorLabel.allCases) { option in
                Button(ShortcutCatalog.labelTitle(option)) { onSet(option) }
            }
            Divider()
            Button("No Label") { onSet(nil) }
                .disabled(label == nil)
        } label: {
            // A macOS menu button only shows a label's Text / Image (a
            // SwiftUI Circle is dropped), so the dot is a drawn image.
            Image(nsImage: MacListMarkImage.dot(label.map { NSColor(MacListColors.label($0)) }))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(label?.rawValue ?? "Color label")
    }
}

/// Pick / reject flag with a menu to change it.
private struct MacListFlagControl: View {
    let flag: Flag
    let onSet: (Flag) -> Void

    var body: some View {
        Menu {
            Button(ShortcutCatalog.pick.menuTitle) { onSet(.pick) }
            Button(ShortcutCatalog.reject.menuTitle) { onSet(.reject) }
            Button(ShortcutCatalog.unflag.menuTitle) { onSet(.none) }
                .disabled(flag == .none)
        } label: {
            // Drawn in colour: a menu button tints plain symbols as templates.
            switch flag {
            case .pick:
                Image(nsImage: MacListMarkImage.symbol("flag.fill", color: NSColor(Theme.pick)))
            case .reject:
                Image(nsImage: MacListMarkImage.symbol("xmark", color: NSColor(Theme.reject)))
            case .none:
                Image(nsImage: MacListMarkImage.symbol("flag", color: NSColor(Theme.textTertiary).withAlphaComponent(0.6)))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(flag == .pick ? "Pick" : flag == .reject ? "Reject" : "Flag")
    }
}

/// Non-template images for the label / flag menu buttons, centred on a
/// canvas big enough to be an easy click target.
enum MacListMarkImage {
    static let canvas = NSSize(width: 28, height: 22)

    /// Filled dot in `color`, or an empty ring for no label.
    static func dot(_ color: NSColor?, diameter: CGFloat = 11) -> NSImage {
        let image = NSImage(size: canvas, flipped: false) { rect in
            let dot = NSRect(x: rect.midX - diameter / 2, y: rect.midY - diameter / 2,
                             width: diameter, height: diameter)
            if let color {
                color.setFill()
                NSBezierPath(ovalIn: dot).fill()
            } else {
                NSColor(Theme.textTertiary).withAlphaComponent(0.6).setStroke()
                let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.5, dy: 0.5))
                ring.lineWidth = 1
                ring.stroke()
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    /// SF Symbol drawn in `color`.
    static func symbol(_ name: String, color: NSColor) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let glyph = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return NSImage(size: canvas) }
        let image = NSImage(size: canvas, flipped: false) { rect in
            let size = glyph.size
            glyph.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                  width: size.width, height: size.height))
            return true
        }
        image.isTemplate = false
        return image
    }
}

enum MacListColors {
    static func label(_ label: ColorLabel) -> Color {
        switch label {
        case .red: return .red
        case .yellow: return .yellow
        case .green: return .green
        case .blue: return .blue
        case .purple: return .purple
        }
    }
}

// MARK: - Preview pane

/// Large preview of the current photo with its file name underneath, like
/// Bridge's Preview panel. Shows a cached image at once, then a sharper one
/// once the keyboard stops on the photo for a moment.
struct MacListPreview: View {
    let item: CardItem?
    let meta: MacListMetaCache

    @State private var image: PlatformImage?
    @State private var shownID: String?
    @State private var sharpState: SharpLoadState = .idle
    @State private var paneSize: CGSize = .zero

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                if let item, let image, shownID == item.id {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .overlay {
                            if item.kind == .video {
                                Image(systemName: "play.circle.fill")
                                    .font(.system(size: 40))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .shadow(radius: 4)
                            }
                        }
                } else if item != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Text("No photo selected")
                        .font(.callout)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { MacSharpLoadBadge(state: sharpState) }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { paneSize = $0 }
            Text(verbatim: item.map { MacListFormat.fileName(for: $0, originalFilename: meta.entries[$0.id]?.originalFilename) } ?? " ")
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(height: 18)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
        .task(id: item?.id) { await load() }
    }

    private func load() async {
        sharpState = .idle
        guard let item else {
            image = nil
            shownID = nil
            return
        }
        let id = item.id
        let target = ImageSizing.decodeTarget(
            view: paneSize == .zero ? CGSize(width: 800, height: 600) : paneSize,
            scale: ImageSizing.currentScale,
            imagePixels: meta.entries[id]?.pixelSize,
            zoomed: false
        )
        if item.kind != .video, let hit = ThumbnailStore.shared.cachedSharp(for: item, maxPixel: target) {
            image = hit
            shownID = id
            return
        }
        if let cached = ThumbnailStore.shared.cachedPreview(for: item) {
            image = cached
            shownID = id
        }
        if shownID != id, let thumb = await ThumbnailStore.shared.thumbnail(for: item, maxPixel: MacListView.thumbPixels) {
            guard !Task.isCancelled else { return }
            image = thumb
            shownID = id
        }
        // Only decode a sharp version once the keyboard rests on the photo,
        // so holding down-arrow stays instant.
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled, item.kind != .video else { return }
        sharpState = .loading(progress: nil)
        let result = await ThumbnailStore.shared.sharpImage(for: item, maxPixel: target) { p in
            Task { @MainActor in
                if shownID == id, case .loading = sharpState { sharpState = .loading(progress: p) }
            }
        }
        guard !Task.isCancelled else { return }
        if let sharp = result.image { image = sharp; shownID = id }
        sharpState = result.isFinal ? .idle : (item.assetLocalID != nil ? .unavailable : .idle)
    }
}
