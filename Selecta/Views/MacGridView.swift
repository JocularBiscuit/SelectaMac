import SwiftUI
import AppKit

/// The culling grid, Mac-native: click / ⌘-click / ⇧-click to select with
/// the mouse, drag across photos to select a run, keyboard to rate and flag
/// and move — the equivalent of iOS' GridScreen, built for a pointer and a
/// keyboard instead of touch. Outside numbering mode a click only selects;
/// in numbering mode it adds the photo as the next number or removes it.
struct MacGridView: View {
    @Bindable var library: Library
    let actions: MacProjectActions
    /// Take keyboard focus as soon as the grid appears (false while the
    /// sidebar is being driven with the keyboard).
    var autofocus: Bool = true
    /// Each new value moves keyboard focus into the grid.
    var focusRequest: Int = 0
    var onOpenLoupe: (String) -> Void

    @FocusState private var isFocused: Bool
    /// The current photo's position: `library.cursorID`, shared with the
    /// list and the loupe (a photo, not an index, so it survives re-sorting).
    private var focusedIndex: Int {
        get { library.cursorID.flatMap { id in items.firstIndex { $0.id == id } } ?? 0 }
        nonmutating set { if items.indices.contains(newValue) { library.cursorID = items[newValue].id } }
    }
    /// Anchor for ⇧-click / ⇧-arrow ranges: the last clicked photo or the
    /// photo the last drag ended on.
    @State private var anchorID: String?
    @State private var gridWidth: CGFloat = 0
    /// What the current mouse press does (nil = no press).
    @State private var pointerPress: MacGridPointerPress?
    /// True while the mouse button is down on the grid. SwiftUI resets it
    /// even when the gesture is cancelled (no `onEnded`), and then clears a
    /// stale `pointerPress` so the next press always starts fresh.
    @GestureState private var isPressing = false
    /// Thumbnail size at the start of a trackpad pinch.
    @State private var pinchBaseSize: Double?
    @AppStorage(SettingsKeys.thumbSize) private var thumbSize = Double(MacGridMetrics.defaultSize)
    @AppStorage(SettingsKeys.showFilenames) private var showFilenames = false

    private var items: [CardItem] { library.filteredItems }
    /// The ONE source for both the LazyVGrid layout and the pointer/arrow
    /// maths, so drag-select and ↑/↓ stay right at every thumbnail size.
    private var metrics: MacGridMetrics { MacGridMetrics(width: gridWidth, size: CGFloat(thumbSize)) }
    private let gridSpace = "cullGrid"

    var body: some View {
        VStack(spacing: 0) {
            MacProjectHeader(library: library, actions: actions)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [metrics.gridItem], spacing: MacGridMetrics.spacing) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            cell(item, index: index)
                        }
                    }
                    .padding(MacGridMetrics.padding)
                    .overlay(alignment: .topLeading) { insertionLine }
                    .coordinateSpace(name: gridSpace)
                    .background(MacWidthReader(width: $gridWidth))
                    // ONE pointer gesture for click, double-click, drag-select
                    // and numbering. It acts on mouse-down, so selection (and
                    // so the target of the next key) changes instantly, and
                    // no tap gesture waits for a possible double-click.
                    .gesture(pointerGesture)
                    .onChange(of: isPressing) { _, pressing in
                        if !pressing, pointerPress != nil { pointerPress = nil }
                    }
                    .animation(nil, value: thumbSize)
                }
                .simultaneousGesture(pinchGesture)
                .onChange(of: focusedIndex) { _, newValue in
                    guard items.indices.contains(newValue) else { return }
                    withAnimation(nil) { proxy.scrollTo(items[newValue].id, anchor: nil) }
                }
                .onChange(of: thumbSize) { _, _ in
                    // Keep the focused photo in view while the grid reflows.
                    guard items.indices.contains(focusedIndex) else { return }
                    withAnimation(nil) { proxy.scrollTo(items[focusedIndex].id, anchor: nil) }
                }
            }
            .overlay { MacNumberedEmptyState(library: library, isEmpty: items.isEmpty) }
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .copiesOriginals { copyItems }
            .copyOutBadge()
            .onAppear {
                library.cursorID = MacCursor.current(cursor: library.cursorID, in: items.map(\.id),
                                                     selection: library.orderedSelection)
                if autofocus { MacContentFocus.claim($isFocused) }
            }
            .onChange(of: focusRequest) { _, _ in MacContentFocus.claim($isFocused) }
            // One consolidated handler (rather than several stacked
            // `.onKeyPress` modifiers with less certain interaction) —
            // inspects key/characters/modifiers directly, so every case is
            // handled predictably in one place. Arrows also take the held
            // key's repeats, everything else only the first press.
            .onKeyPress(phases: MacKeyNavigation.phases) { press in
                guard MacKeyNavigation.accepts(press.key, phase: press.phase) else { return .ignored }
                // Keyboard numbering: N, ⇧N, ⌥←/→ and (numbering mode) digits.
                if press.phase != .repeat || MacKeyNavigation.isArrow(press.key),
                   let numberKey = MacNumberKeys.action(
                    key: press.key, characters: press.characters, modifiers: press.modifiers,
                    isNumbering: actions.isNumbering, isList: false),
                   handleNumberKey(numberKey) {
                    return .handled
                }
                // A typed number being built: Return applies, Esc cancels,
                // ⌫ edits.
                if actions.hasNumberBuffer {
                    switch press.key {
                    case .return:
                        actions.commitNumberBuffer()
                        return .handled
                    case .escape:
                        actions.cancelNumberBuffer()
                        return .handled
                    case .delete:
                        actions.backspaceNumberBuffer()
                        return .handled
                    default: break
                    }
                }
                switch press.key {
                case .leftArrow, .rightArrow, .upArrow, .downArrow:
                    actions.commitNumberBuffer()
                    handleArrow(press.key, shift: press.modifiers.contains(.shift))
                    return .handled
                case .return, .space:
                    // Always the current photo (the cursor), never the
                    // first selected one or the shift-click anchor.
                    guard let id = currentID() else { return .ignored }
                    actions.commitNumberBuffer()
                    onOpenLoupe(id)
                    return .handled
                case .escape:
                    if actions.isNumbering {
                        actions.setNumbering(false)
                        return .handled
                    }
                    if !library.selection.isEmpty {
                        library.selection.removeAll()
                        return .handled
                    }
                    return .ignored
                case .delete, .deleteForward:
                    // ⌘⌫ = Remove from Project (asks first), like Finder's
                    // "Move to Trash" but only the project forgets them.
                    guard press.modifiers.contains(.command), library.openedProject != nil else { return .ignored }
                    let ids = library.selection.isEmpty ? currentID().map { Set([$0]) } ?? [] : library.selection
                    actions.requestRemove(ids: ids)
                    return .handled
                default: break
                }
                // ⌘+ / ⌘- are View-menu items plus MacThumbnailZoomKeyMonitor
                // (layout-safe), not handled here.
                if press.modifiers.contains(.command), press.characters == "a" {
                    guard !actions.isNumbering else { return .handled }
                    library.selection = Set(items.map(\.id))
                    return .handled
                }
                guard press.modifiers.isEmpty else { return .ignored }
                if press.characters.lowercased() == "l", library.openedProject != nil {
                    actions.setLayout(.list)
                    return .handled
                }
                if let key = MacPhotoKey.action(for: press.characters) {
                    handlePhotoKey(key)
                    return .handled
                }
                return .ignored
            }
            MacProjectFooter(
                library: library,
                actions: actions,
                count: items.count,
                hint: actions.canReorderByDrag
                    ? "Drag photos to reorder · N add / remove number · ⌥-drag to copy out · ⌘C copy · 0–5 rate · P pick · X reject · Return to view"
                    : "Click to select · drag across for more · N add / remove number · ⌥-drag to copy out · ⌘C copy · 0–5 rate · P pick · X reject · Return to view"
            )
        }
        .animation(nil, value: actions.isNumbering)
        .animation(nil, value: library.selection)
    }

    // MARK: Cell

    private func cell(_ item: CardItem, index: Int) -> some View {
        MacThumbCell(
            item: item,
            isFocused: library.cursorID.map { $0 == item.id } ?? (index == 0),
            isSelected: library.selection.contains(item.id),
            showCheckbox: !actions.isNumbering,
            showFilename: showFilenames,
            maxPixel: metrics.thumbnailPixels,
            onNeedsRawCheck: { library.checkRawFlagIfNeeded(itemID: $0) },
            numbering: actions.isNumbering ? MacThumbCell.Numbering(next: library.nextClickNumber) : nil
        )
        .overlay { numberEntryBadge(for: item) }
        .id(item.id)
        .contextMenu { contextMenu(for: item) }
        // Clicks are handled by the grid's `pointerGesture`, not here.
    }

    @ViewBuilder
    private func contextMenu(for item: CardItem) -> some View {
        let ids = actions.targetIDs(for: item.id)
        let idSet = Set(ids)
        Button("Open") { onOpenLoupe(item.id) }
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

    // MARK: Selection

    /// Mouse-down on a photo acts at once (select, ⌘/⇧-click, or open on
    /// a double-click); moving with the button held drag-selects the run.
    /// In numbering mode a click (press and release on the same photo)
    /// adds or removes its number and dragging selects nothing; outside it
    /// a click never changes a number.
    ///
    /// Why one DragGesture instead of `onTapGesture(count: 2)` plus
    /// `onTapGesture(count: 1)` on each cell: the single tap then waits for
    /// the double-click timeout, so a key pressed right after a click hit
    /// the previous selection; and the cells' taps competed with the grid's
    /// drag gesture, which in numbering mode left clicks doing nothing.
    private var pointerGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(gridSpace))
            .updating($isPressing) { _, state, _ in state = true }
            .onChanged { value in
                // A mouse-down always starts a new press: a stale state from
                // a press whose mouse-up never reached this gesture (a
                // double-click that opened the loupe, a cancelled drag)
                // must not swallow it.
                if NSApp.currentEvent?.type == .leftMouseDown { pointerPress = nil }
                if pointerPress == nil {
                    guard let start = metrics.cellIndex(at: value.startLocation, count: items.count) else {
                        pointerPress = .ignored
                        return
                    }
                    beginPress(at: start)
                }
                if case .draggingOut(var out)? = pointerPress {
                    if !out.started, !MacGridClick.isClick(translation: value.translation) {
                        out.started = true
                        pointerPress = .draggingOut(out)
                        // ⌥-drag: hand the originals of the selection to the
                        // system drag (Finder, Mail, …). The session ends the
                        // press itself, as it swallows the mouse-up.
                        let picked = items.filter { library.selection.contains($0.id) }
                        if !CopyOutDragSource.begin(items: picked, onEnd: { pointerPress = nil }) {
                            pointerPress = .ignored
                        }
                    }
                    return
                }
                if case .reordering(var drag)? = pointerPress {
                    if !drag.isDragging, !MacGridClick.isClick(translation: value.translation) {
                        drag.isDragging = true
                    }
                    if drag.isDragging {
                        drag.insertion = metrics.insertion(at: value.location, count: items.count)
                    }
                    pointerPress = .reordering(drag)
                    return
                }
                guard case .selecting(let drag)? = pointerPress,
                      let current = metrics.index(at: value.location, count: items.count) else { return }
                let next = drag.selection(to: current, in: items)
                if next != library.selection { library.selection = next }
                focusedIndex = current
                // The photo under the pointer when the drag ends anchors
                // the next ⇧-click.
                anchorID = items[current].id
            }
            .onEnded { value in
                defer { pointerPress = nil }
                if case .draggingOut(let out)? = pointerPress {
                    // ⌥-click without a drag: like a plain click.
                    if !out.started, library.selection != [out.pressedID] { library.selection = [out.pressedID] }
                    return
                }
                if case .reordering(let drag)? = pointerPress {
                    let ids = items.map(\.id)
                    switch MacGridClick.release(
                        drag, translation: value.translation, isNumbering: actions.isNumbering,
                        startIndex: ids.firstIndex(of: drag.pressedID),
                        endIndex: metrics.index(at: value.location, count: items.count)) {
                    case .reorder(let gap):
                        actions.reorder(moving: drag.moving, toGap: gap, displayed: ids)
                    case .numberClick:
                        actions.clickNumber(id: drag.pressedID)
                    case .selectOnly:
                        // A plain click (no drag) on a photo of a larger
                        // selection selects just that photo, like Finder.
                        if library.selection != [drag.pressedID] { library.selection = [drag.pressedID] }
                    case .nothing:
                        break
                    }
                    return
                }
                // Only a real click (same photo, little movement) numbers,
                // and only in numbering mode (`clickNumber` checks it too).
                guard actions.isNumbering, case .numbering(let start)? = pointerPress,
                      MacGridClick.isClick(translation: value.translation),
                      metrics.index(at: value.location, count: items.count) == start,
                      items.indices.contains(start) else { return }
                actions.clickNumber(id: items[start].id)
            }
    }

    /// Insertion line while dragging photos to a new posting position.
    @ViewBuilder
    private var insertionLine: some View {
        if case .reordering(let drag)? = pointerPress, drag.isDragging, let insertion = drag.insertion {
            Rectangle()
                .fill(Theme.accent)
                .frame(width: 3, height: metrics.cellSize)
                .position(x: insertion.x, y: insertion.y + metrics.cellSize / 2)
                .allowsHitTesting(false)
        }
    }

    private func beginPress(at index: Int) {
        isFocused = true
        actions.commitNumberBuffer()
        focusedIndex = index
        if actions.isNumbering {
            // A double-click opens the photo and takes its first click's
            // number change back; it never numbers on its own.
            if Self.currentClickCount >= 2 {
                pointerPress = .ignored
                if actions.clickNumber(id: items[index].id, clickCount: 2) { onOpenLoupe(items[index].id) }
                return
            }
            // Shown in posting order: a drag past the slop re-orders, a
            // click on release still numbers (never both).
            if actions.canReorderByDrag {
                let id = items[index].id
                pointerPress = .reordering(MacReorderDrag(pressedID: id, moving: [id], numbersOnClick: true))
                return
            }
            pointerPress = .numbering(start: index)
            return
        }
        let modifiers = NSEvent.modifierFlags
        let id = items[index].id
        // ⌥ + drag copies the originals out (wins over drag-select and
        // reorder). Pressing a photo outside the selection selects it first.
        if modifiers.contains(.option), !modifiers.contains(.shift), !modifiers.contains(.command) {
            if !library.selection.contains(id) { library.selection = [id] }
            anchorID = id
            pointerPress = .draggingOut(MacDragOut(pressedID: id))
            return
        }
        // Sorted by Number: a plain press may start a drag that re-numbers.
        // Pressing a photo that is already selected keeps the selection, so
        // the whole selection can be dragged.
        if actions.canReorderByDrag, !modifiers.contains(.shift), !modifiers.contains(.command) {
            let clickCount = Self.currentClickCount
            if !library.selection.contains(id) { library.selection = [id] }
            anchorID = id
            let moving = items.map(\.id).filter { library.selection.contains($0) }
            pointerPress = .reordering(MacReorderDrag(pressedID: id, moving: moving))
            if clickCount >= 2 { onOpenLoupe(id) }
            return
        }
        let press = MacGridClick.press(
            at: index,
            in: items.map(\.id),
            selection: library.selection,
            anchorID: anchorID,
            shift: modifiers.contains(.shift),
            command: modifiers.contains(.command),
            clickCount: Self.currentClickCount
        )
        if press.selection != library.selection { library.selection = press.selection }
        anchorID = items[index].id
        pointerPress = .selecting(press.drag)
        if press.opensLoupe { onOpenLoupe(items[index].id) }
    }

    /// Click count of the mouse-down being handled (2 = double-click).
    private static var currentClickCount: Int {
        guard let event = NSApp.currentEvent,
              [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) else { return 1 }
        return event.clickCount
    }

    /// Trackpad pinch resizes thumbnails, snapping to the Settings slider's
    /// 10 pt steps.
    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if pinchBaseSize == nil { pinchBaseSize = thumbSize }
                setThumbSize((pinchBaseSize ?? thumbSize) * value.magnification)
            }
            .onEnded { _ in pinchBaseSize = nil }
    }

    private func setThumbSize(_ proposed: Double) {
        let next = Double(MacGridMetrics.clampedSize(CGFloat(proposed)))
        guard next != thumbSize else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { thumbSize = next }
    }

    /// What ⌘C copies: the selection in display order, else the focused photo.
    private var copyItems: [CardItem] {
        if library.selection.isEmpty {
            return currentID().flatMap { library.item(id: $0) }.map { [$0] } ?? []
        }
        return items.filter { library.selection.contains($0.id) }
    }

    /// The current photo (the keyboard cursor): what Space / Return open
    /// and what N numbers.
    private func currentID() -> String? {
        MacCursor.current(cursor: library.cursorID, in: items.map(\.id), selection: library.orderedSelection)
    }

    /// Runs a numbering key on the current photo. False = not handled here
    /// (nothing to act on), so the key falls through.
    private func handleNumberKey(_ key: MacNumberKeyAction) -> Bool {
        switch key {
        case .toggleCurrent:
            guard actions.isInProject, let id = currentID() else { return false }
            actions.commitNumberBuffer()
            actions.toggleNumber(id: id)
        case .numberSelection:
            guard actions.isInProject, !library.selection.isEmpty else { return false }
            actions.numberSelectionInOrder()
        case .move(let delta):
            guard actions.isInProject, let id = currentID() else { return false }
            actions.moveNumber(id: id, by: delta)
        case .digit(let digit):
            guard let id = currentID() else { return false }
            actions.typeNumberDigit(digit, target: id)
        }
        return true
    }

    /// "Number: 12" while a number is being typed for this photo.
    @ViewBuilder
    private func numberEntryBadge(for item: CardItem) -> some View {
        if actions.numberBufferTarget == item.id, actions.hasNumberBuffer {
            Text(actions.numberBuffer.display)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.black.opacity(0.75), in: Capsule())
                .overlay(Capsule().stroke(Theme.accent, lineWidth: 1))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(6)
                .allowsHitTesting(false)
        }
    }

    private func handleArrow(_ key: KeyEquivalent, shift: Bool) {
        // Column count from the grid's real width (same formula as the
        // adaptive layout), so ↑/↓ move exactly one row. A stale
        // focusedIndex (e.g. from before a filter shrank the list) is
        // clamped inside, so the result always indexes `items`.
        guard let newIndex = MacKeyNavigation.gridIndex(
            from: focusedIndex, key: key, columns: metrics.columns, count: items.count
        ) else { return }
        focusedIndex = newIndex
        guard !actions.isNumbering else { return }
        let id = items[newIndex].id
        if shift {
            library.selection = Set(MacRangeSelection.ids(from: anchorID ?? id, to: id, in: items.map(\.id)))
        } else {
            anchorID = id
            library.selection = [id]
        }
    }

    private func handlePhotoKey(_ key: MacPhotoKey) {
        let ids: Set<String>
        if actions.isNumbering {
            ids = items.indices.contains(focusedIndex) ? [items[focusedIndex].id] : []
        } else {
            ids = library.selection.isEmpty ? currentID().map { Set([$0]) } ?? [] : library.selection
        }
        key.apply(to: ids, in: library)
    }
}

// MARK: - Shared grid helpers (also used by MacPickingView)

/// Layout math for the culling grid: builds the `GridItem` the LazyVGrid
/// uses AND maps a pointer location or an arrow key to a cell index without
/// measuring every cell — one source, so both always agree.
///
/// `size` is the minimum cell width (the "Thumbnail size" setting). The
/// maximum is set so cells always share the row evenly (an adaptive item
/// never exceeds `2 × size + spacing`), which keeps the grid flush left and
/// the x maths exact.
struct MacGridMetrics {
    static let defaultSize: CGFloat = 160
    static let sizeRange: ClosedRange<CGFloat> = 100...320
    /// Matches the Settings slider step; ⌘+ / ⌘- move two of them.
    static let sizeStep: CGFloat = 20
    static let spacing: CGFloat = 3
    static let padding: CGFloat = 3
    /// Default-size grid (used by views without a size setting).
    static var gridItem: GridItem { MacGridMetrics(width: 0).gridItem }

    static func clampedSize(_ proposed: CGFloat) -> CGFloat {
        let snapped = (proposed / 10).rounded() * 10
        return min(sizeRange.upperBound, max(sizeRange.lowerBound, snapped))
    }

    /// Width of the padded grid (as measured on the padded LazyVGrid).
    let width: CGFloat
    /// Minimum cell width; clamped into `sizeRange`.
    var size: CGFloat = MacGridMetrics.defaultSize

    private var minimum: CGFloat { Self.clampedSize(size) }
    private var maximum: CGFloat { minimum * 2 + Self.spacing }
    private var inner: CGFloat { max(0, width - Self.padding * 2) }

    var gridItem: GridItem { GridItem(.adaptive(minimum: minimum, maximum: maximum), spacing: Self.spacing) }

    var columns: Int {
        guard width > 0 else { return 5 }
        return max(1, Int((inner + Self.spacing) / (minimum + Self.spacing)))
    }

    var cellSize: CGFloat {
        min(maximum, (inner - Self.spacing * CGFloat(columns - 1)) / CGFloat(columns))
    }

    /// Thumbnail decode size in device pixels (Retina), snapped to the
    /// store's buckets so resizing reuses cached thumbnails.
    static var backingScale: CGFloat { NSScreen.main?.backingScaleFactor ?? 2 }

    var thumbnailPixels: CGFloat {
        let wanted = (width > 0 ? cellSize : minimum) * Self.backingScale
        return wanted <= 400 ? 400 : 640
    }

    /// Item index under `point` (in the padded grid's coordinate space),
    /// clamped into the grid horizontally so dragging past the edge keeps
    /// selecting the nearest column.
    func index(at point: CGPoint, count: Int) -> Int? {
        guard width > 0, count > 0 else { return nil }
        let pitch = cellSize + Self.spacing
        let x = min(max(point.x - Self.padding, 0), CGFloat(columns) * pitch - 1)
        let y = max(point.y - Self.padding, 0)
        let index = Int(y / pitch) * columns + Int(x / pitch)
        return min(index, count - 1)
    }

    /// The gap between photos nearest to `point` (for drag-reorder): the
    /// left or right edge of the cell under it, whichever is closer.
    /// Past the last photo it is the gap after the last photo.
    func insertion(at point: CGPoint, count: Int) -> MacGridInsertion? {
        guard width > 0, count > 0 else { return nil }
        let pitch = cellSize + Self.spacing
        let row = Int(max(point.y - Self.padding, 0) / pitch)
        let fraction = min(max((point.x - Self.padding) / pitch, 0), CGFloat(columns))
        var index = row * columns + Int(fraction.rounded())
        var gapRow = row, gapColumn = Int(fraction.rounded())
        if index >= count {
            index = count
            gapRow = count % columns == 0 ? count / columns - 1 : count / columns
            gapColumn = count % columns == 0 ? columns : count % columns
        }
        let x = Self.padding + CGFloat(gapColumn) * pitch - Self.spacing / 2
        let y = Self.padding + CGFloat(gapRow) * pitch
        return MacGridInsertion(index: index, x: x, y: y)
    }

    /// The photo exactly under `point`, or nil in the padding, the gaps
    /// between cells and the empty space after the last photo, so a click
    /// there is not a click on a photo (unlike `index(at:)`, which clamps
    /// for dragging).
    func cellIndex(at point: CGPoint, count: Int) -> Int? {
        guard width > 0, count > 0 else { return nil }
        let pitch = cellSize + Self.spacing
        let x = point.x - Self.padding, y = point.y - Self.padding
        guard x >= 0, y >= 0, x < CGFloat(columns) * pitch,
              x.truncatingRemainder(dividingBy: pitch) < cellSize,
              y.truncatingRemainder(dividingBy: pitch) < cellSize else { return nil }
        let index = Int(y / pitch) * columns + Int(x / pitch)
        return index < count ? index : nil
    }
}

/// A drag-to-select in progress: everything between `start` and the
/// current cell (reading order) is added to or removed from `base`.
struct MacDragSelection: Equatable {
    let start: Int
    let base: Set<String>
    let adding: Bool

    func selection(to current: Int, in items: [CardItem]) -> Set<String> {
        let range = start <= current ? start...current : current...start
        let ids = range.compactMap { items.indices.contains($0) ? items[$0].id : nil }
        return adding ? base.union(ids) : base.subtracting(ids)
    }
}

/// What a mouse press in the grid is doing until the button goes up.
enum MacGridPointerPress {
    /// Selecting: the press already set the selection, moving extends it.
    case selecting(MacDragSelection)
    /// Numbering mode: release on the same photo numbers it.
    case numbering(start: Int)
    /// Sorted by Number: dragging moves the photos to a new posting place.
    case reordering(MacReorderDrag)
    /// ⌥ held: dragging copies the selected originals out of the app.
    case draggingOut(MacDragOut)
    /// Pressed outside any photo.
    case ignored
}

/// An ⌥-press in the grid or list: a drag past the click slop starts the
/// system drag session, a release before that is a plain click.
struct MacDragOut: Equatable {
    let pressedID: String
    var started = false
}

/// A drag that re-numbers photos (grid or list, sorted by Number).
struct MacReorderDrag: Equatable {
    /// The photo the press started on.
    let pressedID: String
    /// Photos being moved, in display order.
    let moving: [String]
    /// Numbering mode: releasing without a drag numbers the photo.
    var numbersOnClick = false
    /// Moved past the click slop (until then it is still a click).
    var isDragging = false
    /// Where they would land right now.
    var insertion: MacGridInsertion?
}

/// A gap between photos in the grid: `index` 0…count, drawn at (x, y) =
/// the top of the line in the padded grid's coordinates.
struct MacGridInsertion: Equatable {
    let index: Int
    let x: CGFloat
    let y: CGFloat
}

/// Selection maths of one mouse-down in the grid, kept pure for tests.
enum MacGridClick {
    struct Press: Equatable {
        /// Selection right after the mouse-down.
        let selection: Set<String>
        /// Drag-select that continues from this press.
        let drag: MacDragSelection
        /// Plain double-click: open the photo in the loupe.
        let opensLoupe: Bool
    }

    /// Plain click selects only this photo; ⌘ toggles it; ⇧ adds the run
    /// from the anchor. Dragging on from here: plain starts a new run, ⇧
    /// adds to the selection, ⌘ adds or removes (by the first photo's
    /// state before the click).
    static func press(at index: Int, in ids: [String], selection: Set<String>, anchorID: String?,
                      shift: Bool, command: Bool, clickCount: Int) -> Press {
        let id = ids[index]
        if shift {
            let next = selection.union(MacRangeSelection.ids(from: anchorID, to: id, in: ids))
            return Press(selection: next, drag: MacDragSelection(start: index, base: next, adding: true), opensLoupe: false)
        }
        if command {
            let adding = !selection.contains(id)
            let next = adding ? selection.union([id]) : selection.subtracting([id])
            return Press(selection: next, drag: MacDragSelection(start: index, base: selection, adding: adding), opensLoupe: false)
        }
        return Press(selection: [id], drag: MacDragSelection(start: index, base: [], adding: true),
                     opensLoupe: clickCount >= 2)
    }

    /// What letting go of the button does after a reorder-capable press.
    enum Release: Equatable {
        /// Drop the photos into this gap (0…count) of the shown order.
        case reorder(gap: Int)
        /// Numbering mode: a real click on the pressed photo.
        case numberClick
        /// A plain click outside numbering mode: select only that photo.
        case selectOnly
        case nothing
    }

    static func release(_ drag: MacReorderDrag, translation: CGSize, isNumbering: Bool,
                        startIndex: Int?, endIndex: Int?) -> Release {
        if drag.isDragging {
            return drag.insertion.map { .reorder(gap: $0.index) } ?? .nothing
        }
        if drag.numbersOnClick {
            guard isNumbering, isClick(translation: translation),
                  let startIndex, startIndex == endIndex else { return .nothing }
            return .numberClick
        }
        return .selectOnly
    }

    /// Less movement than this between press and release still counts as
    /// a click (a numbering click must not number after a slip-drag).
    static let clickSlop: CGFloat = 6

    static func isClick(translation: CGSize) -> Bool {
        hypot(translation.width, translation.height) < clickSlop
    }
}

/// ⇧-click / ⇧-arrow range maths, shared by the grid and the picker. The
/// anchor is the last photo the user clicked or the photo a drag ended on;
/// it is kept as an ID so filtering or re-sorting never points it at a
/// different photo.
enum MacRangeSelection {
    /// Every ID from `anchorID` through `targetID` in display order, both
    /// ends included. A missing anchor (none yet, or filtered out) gives
    /// just the target; a missing target gives nothing.
    static func ids(from anchorID: String?, to targetID: String, in order: [String]) -> [String] {
        guard let target = order.firstIndex(of: targetID) else { return [] }
        guard let anchorID, let anchor = order.firstIndex(of: anchorID) else { return [targetID] }
        return Array(order[min(anchor, target)...max(anchor, target)])
    }
}

/// Reports a view's width into a binding (only changes on resize).
struct MacWidthReader: View {
    @Binding var width: CGFloat
    var body: some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { width = geo.size.width }
                .onChange(of: geo.size.width) { _, w in width = w }
        }
    }
}

/// "No numbered photos yet" over an empty Numbered tab (grid and list).
struct MacNumberedEmptyState: View {
    let library: Library
    let isEmpty: Bool

    var body: some View {
        if isEmpty, library.projectFolder == .numbered {
            VStack(spacing: 8) {
                Image(systemName: "list.number")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Theme.textTertiary)
                Text("No numbered photos yet · press N or use Numbering mode")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
            }
            .allowsHitTesting(false)
        }
    }
}
