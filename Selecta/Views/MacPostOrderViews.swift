import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Project actions (one per open project window)

/// UI state and named actions of an open project: numbering mode, posting
/// order, preview, set-number prompt, remove-from-project confirmation,
/// sorting and the (not yet wired) map. Owned by MacProjectView and also
/// published as a focused scene value (`\.macProjectActions`) so menu
/// commands and keyboard shortcuts can call the same methods the buttons do.
@MainActor
@Observable
final class MacProjectActions {
    let library: Library

    /// Click-to-number mode (Instagram-style): a click adds the photo as the
    /// next number or, when numbered, removes it. Outside it a click only selects.
    private(set) var isNumbering = false
    /// Photos numbered during this numbering session, for "Undo Last".
    private(set) var numberedThisSession: [String] = []

    var isShowingPostingOrder = false
    var isShowingPreview = false
    /// Set by `openProjectMap()`. Nothing presents a map yet: a later change
    /// wires the map sheet to this flag.
    var isShowingProjectMap = false

    /// Set Number… prompt (the PostOrderMenu equivalent).
    var isShowingSetNumber = false
    var setNumberText = ""
    private(set) var setNumberIDs: [String] = []

    /// Remove-from-project confirmation.
    var isConfirmingRemove = false
    private(set) var pendingRemoveIDs: Set<String> = []

    var isConfirmingClearAllNumbers = false

    init(library: Library) {
        self.library = library
    }

    var isInProject: Bool { library.openedProject != nil }
    var hasNumberedPhotos: Bool { !library.numberedItems.isEmpty }

    // MARK: Numbering mode

    func toggleNumbering() { setNumbering(!isNumbering) }

    func setNumbering(_ on: Bool) {
        guard isNumbering != on else { return }
        guard !on || isInProject else { return }
        // Numbering is a click-on-thumbnails mode: it lives in the grid.
        if on { MacProjectLayout.set(.grid) }
        cancelNumberBuffer()
        clickNumbering.reset()
        isNumbering = on
        numberedThisSession = []
        if on { library.selection.removeAll() }
    }

    /// N: unnumbered → next number; numbered → out of the order, with the
    /// rest closing up.
    func toggleNumber(id: String) {
        guard isInProject, library.item(id: id) != nil else { return }
        clickNumbering.reset()
        if library.togglePostOrder(id: id) {
            numberedThisSession.append(id)
        } else {
            numberedThisSession.removeAll { $0 == id }
        }
    }

    @ObservationIgnored private var clickNumbering = MacClickNumbering()

    /// A mouse click on a photo (`clickCount` 2 = double-click), asked of
    /// every click path. The ONLY place a click can change numbers, and only
    /// in numbering mode: there it adds the photo as the next number or
    /// removes it (the later ones move up). A double-click takes its first
    /// click back. Returns true when the click should open the photo.
    @discardableResult
    func clickNumber(id: String, clickCount: Int = 1) -> Bool {
        let outcome = clickNumbering.click(id, clickCount: clickCount,
                                           order: library.currentPostOrder, isNumbering: isNumbering && isInProject)
        if let order = outcome.order {
            let old = library.currentPostOrder
            library.setPostOrder(order)
            numberedThisSession.removeAll { order[$0] == nil }
            if old[id] == nil, order[id] != nil { numberedThisSession.append(id) }
        }
        return outcome.opensLoupe
    }

    // MARK: Keyboard numbering (grid, list, loupe)

    /// The current photo (`MacCursor`) among the shown photos, nil when none.
    var currentPhotoID: String? {
        MacCursor.current(cursor: library.cursorID, in: library.filteredItems.map(\.id),
                          selection: library.orderedSelection)
    }

    /// N: the current photo gets the next number, or loses its number.
    func toggleNumberAtCursor() {
        commitNumberBuffer()
        if let id = currentPhotoID { toggleNumber(id: id) }
    }

    /// ⇧N: the selection gets the next numbers in click order; photos that
    /// already have a number keep it.
    func numberSelectionInOrder() {
        guard isInProject else { return }
        commitNumberBuffer()
        numberedThisSession += library.appendPostOrder(ids: library.orderedSelection)
    }

    /// ⌥← / ⌥→: the numbered current photo moves one place earlier (-1) or
    /// later (+1); the others shift. The cursor and selection stay on it.
    func moveNumber(id: String, by delta: Int) {
        guard isInProject else { return }
        commitNumberBuffer()
        library.movePostOrder(id: id, by: delta)
    }

    func moveNumberAtCursor(by delta: Int) {
        if let id = currentPhotoID { moveNumber(id: id, by: delta) }
    }

    // Typed number (numbering mode only): digits build `numberBuffer` for the
    // current photo, Return applies, Esc cancels, a pause applies it too.

    private(set) var numberBuffer = MacNumberBuffer()
    /// The photo the typed number is for (the overlay shows near it).
    private(set) var numberBufferTarget: String?
    /// Pause before a typed number applies itself (tests shorten it).
    var numberAutoCommitDelay: TimeInterval = MacNumberBuffer.autoCommitDelay
    @ObservationIgnored private var numberCommitTask: Task<Void, Never>?

    var hasNumberBuffer: Bool { !numberBuffer.isEmpty }

    /// A digit key in numbering mode, for the photo `target`.
    func typeNumberDigit(_ digit: Character, target: String) {
        // Only the views call this, and only in numbering mode (see
        // `MacNumberKeys`).
        guard isInProject else { return }
        // A different photo than the one being typed for: finish that first.
        if let current = numberBufferTarget, current != target { commitNumberBuffer() }
        numberBufferTarget = target
        numberBuffer.append(digit)
        if numberBuffer.isEmpty { numberBufferTarget = nil }
        scheduleNumberCommit()
    }

    func backspaceNumberBuffer() {
        numberBuffer.backspace()
        if numberBuffer.isEmpty { cancelNumberBuffer() } else { scheduleNumberCommit() }
    }

    /// Applies the typed number to its photo: it is inserted at that place
    /// (clamped to 1…N) and the photos from there on move one later, so the
    /// order stays 1…N. Unlike Set Number… this never leaves a gap.
    func commitNumberBuffer() {
        numberCommitTask?.cancel()
        numberCommitTask = nil
        defer { numberBuffer.clear(); numberBufferTarget = nil }
        guard let id = numberBufferTarget, let number = numberBuffer.value,
              library.item(id: id) != nil else { return }
        let wasNumbered = library.item(id: id)?.postOrder != nil
        clickNumbering.reset()
        library.insertPostOrder(id: id, at: number)
        if !wasNumbered { numberedThisSession.append(id) }
    }

    func cancelNumberBuffer() {
        numberCommitTask?.cancel()
        numberCommitTask = nil
        numberBuffer.clear()
        numberBufferTarget = nil
    }

    private func scheduleNumberCommit() {
        numberCommitTask?.cancel()
        guard !numberBuffer.isEmpty else { return }
        let delay = numberAutoCommitDelay
        numberCommitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.commitNumberBuffer()
        }
    }

    var canUndoLastNumber: Bool { !numberedThisSession.isEmpty }

    func undoLastNumber() {
        guard let last = numberedThisSession.popLast() else { return }
        library.removePostOrderClosingGap(id: last)
    }

    // MARK: Undo (⌘Z)

    /// What ⌘Z undoes: the last number while numbering, otherwise the last
    /// rating / flag / label change.
    enum UndoTarget: Equatable {
        case lastNumber
        case rating
    }

    var undoTarget: UndoTarget { isNumbering ? .lastNumber : .rating }

    var canUndo: Bool {
        switch undoTarget {
        case .lastNumber: return canUndoLastNumber
        case .rating: return library.canUndo
        }
    }

    /// The one action behind Edit ▸ Undo (⌘Z) and the toolbar Undo button.
    func undo() {
        switch undoTarget {
        case .lastNumber: undoLastNumber()
        case .rating: library.undo()
        }
    }

    // MARK: Grid / List

    /// Switches the project between grid and list (remembered in settings).
    /// The list has no numbering mode, so switching to it ends numbering.
    func setLayout(_ layout: MacProjectLayout) {
        if layout == .list { setNumbering(false) }
        MacProjectLayout.set(layout)
    }

    // MARK: Drag to reorder (grid and list, sorted by Number)

    /// Dragging photos re-numbers them while the photos are shown in
    /// posting order (the Numbered tab, or Number ascending), also in
    /// numbering mode; otherwise a drag selects.
    var canReorderByDrag: Bool {
        isInProject && !library.isSelectingFromGallery && library.isShowingPostingOrder
    }

    /// Drops `moving` into gap `gap` of `displayed` (0 = before the first
    /// shown photo, displayed.count = after the last) and renumbers.
    func reorder(moving: [String], toGap gap: Int, displayed: [String]) {
        guard canReorderByDrag, let project = library.openedProject else { return }
        let numberedOrder = project.postOrder.sorted { $0.value < $1.value }.map(\.key)
        guard let sequence = MacPostOrderReorder.sequence(
            numberedOrder: numberedOrder,
            displayed: displayed,
            numbered: Set(project.postOrder.keys),
            moving: moving,
            gap: gap
        ) else { return }
        library.setPostOrderSequence(sequence)
        numberedThisSession = []
    }

    // MARK: Posting order & preview

    func showPostingOrder() {
        guard isInProject else { return }
        isShowingPostingOrder = true
    }

    func showPreview() {
        guard hasNumberedPhotos else { return }
        isShowingPreview = true
    }

    func requestClearAllNumbers() {
        guard hasNumberedPhotos else { return }
        isConfirmingClearAllNumbers = true
    }

    func clearAllNumbers() {
        library.clearAllPostOrder()
        numberedThisSession = []
    }

    // MARK: Map (placeholder)

    func openProjectMap() {
        guard isInProject else { return }
        isShowingProjectMap = true
    }

    // MARK: Set number

    /// The photos an action on `item` applies to: the whole selection (in
    /// click order) when the item is part of it, otherwise just that item —
    /// the Finder convention for context menus.
    func targetIDs(for itemID: String?) -> [String] {
        if let itemID, !library.selection.contains(itemID) { return [itemID] }
        return library.orderedSelection
    }

    func setNumberForSelection() { requestSetNumber(ids: library.orderedSelection) }

    func requestSetNumber(ids: [String]) {
        guard isInProject, !ids.isEmpty else { return }
        setNumberIDs = ids
        if ids.count == 1, let current = library.item(id: ids[0])?.postOrder {
            setNumberText = String(current)
        } else {
            setNumberText = String(library.nextFreePostOrder)
        }
        isShowingSetNumber = true
    }

    /// Numbers `setNumberIDs` start, start+1, … (older holders move later).
    func applySetNumber() {
        defer { setNumberIDs = [] }
        guard let number = Int(setNumberText.trimmingCharacters(in: .whitespaces)), number >= 1 else { return }
        library.placePostOrder(ids: setNumberIDs, startingAt: number)
    }

    var setNumberMessage: String {
        setNumberIDs.count == 1
            ? "Number for this photo. A photo already using it moves later, and so does everything right after it."
            : "Numbers the \(setNumberIDs.count) photos in the order you selected them, starting here. Photos already using these numbers move later."
    }

    func hasNumber(_ ids: [String]) -> Bool {
        ids.contains { library.item(id: $0)?.postOrder != nil }
    }

    func clearNumbers(ids: [String]) {
        library.clearPostOrder(ids: Set(ids))
        numberedThisSession.removeAll { ids.contains($0) }
    }

    func clearNumbersForSelection() { clearNumbers(ids: library.orderedSelection) }

    func closeNumberGaps() { library.closePostOrderGaps() }

    // MARK: Remove from project

    /// Asks for confirmation, then removes the selection from the project.
    func removeSelectionFromProject() { requestRemove(ids: Set(library.selection)) }

    func requestRemove(ids: Set<String>) {
        guard isInProject, !ids.isEmpty else { return }
        pendingRemoveIDs = ids
        isConfirmingRemove = true
    }

    func confirmRemove() {
        let ids = pendingRemoveIDs
        pendingRemoveIDs = []
        numberedThisSession.removeAll { ids.contains($0) }
        library.removeFromOpenProject(ids: ids)
    }

    var removeTitle: String {
        let n = pendingRemoveIDs.count
        return "Remove \(n) \(n == 1 ? "photo" : "photos") from this project?"
    }

    // MARK: Folders & sorting

    func setFolder(_ folder: Library.ProjectFolder) {
        library.projectFolder = folder
    }

    /// Sort keys in menu order. Inside a project "Number" comes first.
    var sortKeys: [SortKey] {
        let base = SortKey.allCases.filter { $0 != .postingOrder }
        return isInProject ? [.postingOrder] + base : base
    }

    static func title(for key: SortKey) -> String {
        key == .postingOrder ? "Number" : key.rawValue
    }

    /// Switch sort key with a sensible first direction (numbers and names
    /// ascending, everything else newest/highest first).
    func setSort(_ key: SortKey) {
        guard library.sortKey != key else { return }
        library.sortKey = key
        switch key {
        case .postingOrder, .filename, .fileType, .camera: library.sortAscending = true
        case .captureTime, .rating: library.sortAscending = false
        }
    }

    func toggleSortDirection() { library.sortAscending.toggle() }
}

// MARK: - Drag-reorder maths

/// Where dragged photos land in the posting order, kept pure for tests.
/// The photos are shown numbered first (1, 2, 3 …), unnumbered after.
enum MacPostOrderReorder {
    /// The new posting order (every numbered id, first = 1) after dropping
    /// `moving` into gap `gap` of `displayed`, or nil when nothing changes.
    ///
    /// - Between numbered photos (or right after the last one): the moving
    ///   photos take that place, numbered or not; everything after moves
    ///   one later per photo.
    /// - Further back, among the unnumbered photos: numbered photos become
    ///   the last numbers (they stay numbered); unnumbered ones stay as
    ///   they are.
    /// - `numberedOrder` covers the whole project, so numbered photos hidden
    ///   by a filter keep their place relative to the shown ones.
    static func sequence(numberedOrder: [String], displayed: [String], numbered: Set<String>,
                         moving: [String], gap: Int) -> [String]? {
        guard !moving.isEmpty else { return nil }
        let gap = max(0, min(displayed.count, gap))
        let movingSet = Set(moving)
        let firstUnnumbered = displayed.firstIndex { !numbered.contains($0) } ?? displayed.count
        // Moving photos in their on-screen order.
        let ordered = displayed.filter(movingSet.contains) + moving.filter { !displayed.contains($0) }

        let toMove: [String]
        var before: String?
        if gap > firstUnnumbered {
            toMove = ordered.filter(numbered.contains)
            before = nil
        } else {
            toMove = ordered
            before = displayed[gap...].first { numbered.contains($0) && !movingSet.contains($0) }
        }
        guard !toMove.isEmpty else { return nil }
        let toMoveSet = Set(toMove)
        var result = numberedOrder.filter { !toMoveSet.contains($0) }
        let index = before.flatMap { result.firstIndex(of: $0) } ?? result.count
        result.insert(contentsOf: toMove, at: index)
        return result == numberedOrder ? nil : result
    }
}

// MARK: Focused value (for menu commands / shortcuts)

struct MacProjectActionsKey: FocusedValueKey {
    typealias Value = MacProjectActions
}

extension FocusedValues {
    /// The focused window's open project actions (nil outside a project).
    var macProjectActions: MacProjectActions? {
        get { self[MacProjectActionsKey.self] }
        set { self[MacProjectActionsKey.self] = newValue }
    }
}

// MARK: - Number menu (Set Number… / Clear / Close Gaps)

/// Posting-order menu items for a set of photos. Used in the batch bar and
/// in thumbnail context menus.
struct MacPostOrderMenuItems: View {
    let actions: MacProjectActions
    let ids: [String]

    var body: some View {
        Button("Set Number…") { actions.requestSetNumber(ids: ids) }
            .disabled(ids.isEmpty || !actions.isInProject)
        if actions.hasNumber(ids) {
            Button(ids.count == 1 ? "Clear Number" : "Clear Numbers") { actions.clearNumbers(ids: ids) }
        }
        Button("Close Gaps (Renumber 1…N)") { actions.closeNumberGaps() }
            .disabled(!actions.hasNumberedPhotos)
    }
}

// MARK: - Posting order sheet

enum MacArrangeLayout: String, CaseIterable, Identifiable {
    case grid = "Grid"
    case list = "List"
    var id: String { rawValue }
    var icon: String { self == .grid ? "square.grid.3x3" : "list.bullet" }
}

/// The project's numbered photos in posting order. Drag a photo between two
/// others to slot it in (the rest renumber 1…N), ⊖ takes one out (the rest
/// close up), Clear All, Preview, and Share in Order.
struct MacPostingOrderSheet: View {
    @Bindable var library: Library
    let actions: MacProjectActions
    /// Hands the photos, in posting order, to the share flow.
    var onShare: ([CardItem]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var layout: MacArrangeLayout = .grid
    @State private var confirmClear = false
    @State private var showPreview = false

    var body: some View {
        let numbered = library.numberedItems
        VStack(spacing: 0) {
            header(count: numbered.count)
            Theme.hairline.frame(height: 1)
            Group {
                if numbered.isEmpty {
                    emptyState
                } else if layout == .grid {
                    MacArrangeGrid(library: library, numbered: numbered)
                } else {
                    MacArrangeList(library: library, numbered: numbered)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.bg)
            Theme.hairline.frame(height: 1)
            footer(numbered: numbered)
        }
        .frame(minWidth: 640, idealWidth: 760, minHeight: 560, idealHeight: 720)
        .background(Theme.surface)
        .sheet(isPresented: $showPreview) {
            MacPostPreviewView(
                title: library.openedProject?.name ?? "Preview",
                library: library,
                startID: MacPreviewLogic.startID(cursor: actions.currentPhotoID,
                                                 numberedIDs: library.numberedItems.map(\.id))
            )
        }
        .confirmationDialog("Remove all numbers in this project?", isPresented: $confirmClear) {
            Button("Clear All Numbers", role: .destructive) { actions.clearAllNumbers() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("The photos stay in the project. Only their posting numbers go.")
        }
    }

    private func header(count: Int) -> some View {
        HStack(spacing: 12) {
            Text("Posting Order")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            Text(verbatim: "\(count)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
            Spacer()
            Picker("Layout", selection: $layout) {
                ForEach(MacArrangeLayout.allCases) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 160)
            .disabled(count == 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "list.number")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.textTertiary)
            Text("No numbered photos yet")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            Text("Turn on Number in the project, then click photos in the order you want to post them.")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
    }

    private func footer(numbered: [CardItem]) -> some View {
        HStack(spacing: 10) {
            Button("Clear All…", role: .destructive) { confirmClear = true }
                .disabled(numbered.isEmpty)
            Spacer()
            Button {
                showPreview = true
            } label: {
                Label("Preview", systemImage: "play.rectangle")
            }
            .disabled(numbered.isEmpty)
            Button {
                let items = numbered
                dismiss()
                // Let the sheet close first so the picker anchors in the window.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { onShare(items) }
            } label: {
                Label("Share \(numbered.count) in Order", systemImage: "square.and.arrow.up")
            }
            .disabled(numbered.isEmpty)
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .shortcutHint(ShortcutCatalog.closeSheet, alignment: .top)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(EscapeToDismiss { dismiss() })
    }
}

/// Zero-size button that gives a sheet Escape-to-close when its visible
/// buttons already use Return.
struct EscapeToDismiss: View {
    let action: () -> Void
    var body: some View {
        Button("", action: action)
            .keyboardShortcut(.cancelAction)
            .buttonStyle(.plain)
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
    }
}

// MARK: Arrange as a grid (drag between photos)

private struct MacArrangeGrid: View {
    @Bindable var library: Library
    let numbered: [CardItem]

    /// Photo being dragged, and the gap it would drop into (an index in
    /// `numbered` to insert before; == count means at the end).
    @State private var draggingID: String?
    @State private var insertIndex: Int?
    @State private var gridWidth: CGFloat = 0
    /// Tile index under the mouse-down (-1: none) while the button is down.
    @State private var pressStart: Int?
    /// Resets a dragging state whose gesture was cancelled (no `onEnded`).
    @GestureState private var isPressing = false

    private let space = "arrangeGrid"

    private var metrics: MacArrangeGridMetrics { MacArrangeGridMetrics(width: gridWidth) }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: MacArrangeGridMetrics.minimum),
                                             spacing: MacArrangeGridMetrics.spacing)],
                          spacing: MacArrangeGridMetrics.spacing) {
                    ForEach(Array(numbered.enumerated()), id: \.element.id) { index, item in
                        MacArrangeTile(item: item)
                            .opacity(draggingID == item.id && insertIndex != nil ? 0.3 : 1)
                            .overlay(alignment: .topTrailing) { removeButton(item) }
                            .overlay(alignment: .leading) { insertBar(visible: insertIndex == index, edge: -1) }
                            .overlay(alignment: .trailing) {
                                insertBar(visible: index == numbered.count - 1 && insertIndex == numbered.count, edge: 1)
                            }
                            .contextMenu {
                                Button("Move to First") { move(item.id, to: 0) }
                                    .disabled(index == 0)
                                Button("Move to Last") { move(item.id, to: numbered.count) }
                                    .disabled(index == numbered.count - 1)
                                Divider()
                                Button("Take Out of Order") { library.removePostOrderClosingGap(id: item.id) }
                            }
                    }
                }
                .padding(MacArrangeGridMetrics.padding)
                .coordinateSpace(name: space)
                .background(MacWidthReader(width: $gridWidth))
                // The same pointer approach as the project grid (not the
                // system drag and drop, which proved unreliable): ONE
                // zero-distance gesture on the content that acts on
                // mouse-down (a minimum distance let the ScrollView win
                // the press in the sheet). Past the click slop it picks up
                // the tile under the press, the gap nearest the pointer
                // shows the insertion bar, letting go drops it there.
                // ⊖ and the context menu are children and keep their clicks.
                .gesture(reorderGesture)
                .onChange(of: isPressing) { _, pressing in
                    if !pressing { pressStart = nil; draggingID = nil; insertIndex = nil }
                }

                Text("Drag a photo between two others to slot it in; the rest renumber. ⊖ takes one out of the order.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 14)
            }
        }
        .scrollDisabled(draggingID != nil)
        .animation(nil, value: numbered.map(\.id))
        .animation(nil, value: insertIndex)
    }

    private var reorderGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
            .updating($isPressing) { _, state, _ in state = true }
            .onChanged { value in
                // A mouse-down always starts a new press (see the project grid).
                if NSApp.currentEvent?.type == .leftMouseDown { pressStart = nil; draggingID = nil; insertIndex = nil }
                if pressStart == nil {
                    pressStart = metrics.tileIndex(at: value.startLocation, count: numbered.count) ?? -1
                }
                guard let start = pressStart, numbered.indices.contains(start),
                      !MacGridClick.isClick(translation: value.translation) || draggingID != nil else { return }
                if draggingID == nil { draggingID = numbered[start].id }
                let slot = metrics.slot(at: value.location, count: numbered.count)
                if slot != insertIndex { insertIndex = slot }
            }
            .onEnded { value in
                defer { pressStart = nil; draggingID = nil; insertIndex = nil }
                guard let id = draggingID, let target = metrics.slot(at: value.location, count: numbered.count) else { return }
                move(id, to: target)
            }
    }

    private func removeButton(_ item: CardItem) -> some View {
        Button {
            library.removePostOrderClosingGap(id: item.id)
        } label: {
            Image(systemName: "minus.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Theme.reject)
                .font(.system(size: 18))
                .padding(5)
        }
        .buttonStyle(.plain)
        .help("Take out of the order")
        .accessibilityLabel("Take out of the order")
    }

    @ViewBuilder
    private func insertBar(visible: Bool, edge: CGFloat) -> some View {
        if visible && draggingID != nil {
            Capsule()
                .fill(Theme.accent)
                .frame(width: 4)
                .padding(.vertical, 4)
                .offset(x: edge * (MacArrangeGridMetrics.spacing / 2 + 2))
                .allowsHitTesting(false)
        }
    }

    /// Put the dragged photo at `target` (an insert-before index in the
    /// current order); everything else renumbers around it.
    private func move(_ movedID: String, to target: Int) {
        guard let ids = MacArrangeMove.sequence(ids: numbered.map(\.id), moved: movedID, to: target) else { return }
        library.setPostOrderSequence(ids)
    }
}

/// Layout maths of the Arrange grid (adaptive columns, 3:4 tiles) that maps
/// a pointer position to a tile or to the gap nearest it.
struct MacArrangeGridMetrics {
    static let spacing: CGFloat = 8
    static let padding: CGFloat = 12
    static let minimum: CGFloat = 130

    /// Width of the padded grid.
    let width: CGFloat

    var columns: Int { max(1, Int((width - Self.padding * 2 + Self.spacing) / (Self.minimum + Self.spacing))) }
    private var inner: CGFloat { width - Self.padding * 2 }
    var cellWidth: CGFloat { (inner - Self.spacing * CGFloat(columns - 1)) / CGFloat(columns) }
    var tileHeight: CGFloat { cellWidth * 4 / 3 }

    /// The tile exactly under `point` (nil in the gaps and past the last).
    func tileIndex(at point: CGPoint, count: Int) -> Int? {
        guard width > 0, count > 0 else { return nil }
        let x = point.x - Self.padding, y = point.y - Self.padding
        guard x >= 0, y >= 0, x < inner else { return nil }
        let col = min(columns - 1, Int(x / (cellWidth + Self.spacing)))
        let row = Int(y / (tileHeight + Self.spacing))
        let index = row * columns + col
        return index < count ? index : nil
    }

    /// The gap nearest the pointer: left half of a tile → before it, right
    /// half → after it; past the last tile → the end.
    func slot(at point: CGPoint, count: Int) -> Int? {
        guard count > 0, width > 0 else { return nil }
        let x = min(max(point.x - Self.padding, 0), inner - 1)
        let y = max(point.y - Self.padding, 0)
        let col = min(columns - 1, Int(x / (cellWidth + Self.spacing)))
        let row = Int(y / (tileHeight + Self.spacing))
        let index = row * columns + col
        guard index < count else { return count }
        let withinX = x - CGFloat(col) * (cellWidth + Self.spacing)
        return withinX > cellWidth / 2 ? index + 1 : index
    }
}

/// The reorder step shared by the Arrange grid and list.
enum MacArrangeMove {
    /// `ids` with `moved` taken out and put before position `target` of the
    /// ORIGINAL order (== count: at the end); nil when nothing changes.
    static func sequence(ids: [String], moved: String, to target: Int) -> [String]? {
        guard let from = ids.firstIndex(of: moved) else { return nil }
        let target = max(0, min(ids.count, target))
        let destination = target > from ? target - 1 : target
        guard destination != from else { return nil }
        var result = ids
        result.remove(at: from)
        result.insert(moved, at: min(destination, result.count))
        return result
    }

    /// The row under a vertical position (nil above the first or below the last).
    static func rowIndex(y: CGFloat, rowHeight: CGFloat, count: Int) -> Int? {
        guard y >= 0 else { return nil }
        let row = Int(y / rowHeight)
        return row < count ? row : nil
    }

    /// The gap (0…count) nearest a vertical position in a list of fixed-height rows.
    static func rowSlot(y: CGFloat, rowHeight: CGFloat, count: Int) -> Int {
        max(0, min(count, Int((y / rowHeight).rounded())))
    }
}

private struct MacArrangeTile: View {
    let item: CardItem
    @State private var image: PlatformImage?

    var body: some View {
        Color.clear
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
            .overlay {
                ZStack {
                    Theme.cell
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(alignment: .topLeading) {
                MacPostNumberBadge(number: item.postOrder ?? 0)
                    .padding(5)
            }
            .contentShape(Rectangle())
            .task(id: item.id) {
                image = await ThumbnailStore.shared.thumbnail(for: item, maxPixel: 400)
            }
    }
}

/// Accent capsule with a posting number (shared by the arrange views and
/// the preview grid).
struct MacPostNumberBadge: View {
    let number: Int
    var size: CGFloat = 13

    var body: some View {
        Text(verbatim: "\(number)")
            .font(.system(size: size, weight: .bold).monospacedDigit())
            .foregroundStyle(.black)
            .padding(.horizontal, 5)
            .frame(minWidth: size + 11, minHeight: size + 11)
            .background(Theme.accent, in: Capsule())
            .allowsHitTesting(false)
    }
}

// MARK: Arrange as a list (drag rows)

private struct MacArrangeList: View {
    @Bindable var library: Library
    let numbered: [CardItem]

    static let rowHeight: CGFloat = 56
    private let space = "arrangeList"
    @State private var draggingID: String?
    @State private var insertIndex: Int?
    @State private var pressStart: Int?
    @GestureState private var isPressing = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                LazyVStack(spacing: 0) {
                    ForEach(numbered) { item in
                        MacPostingOrderRow(item: item) {
                            library.removePostOrderClosingGap(id: item.id)
                        }
                        .frame(height: Self.rowHeight)
                        .opacity(draggingID == item.id && insertIndex != nil ? 0.3 : 1)
                        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
                        .contentShape(Rectangle())
                    }
                }
                .padding(.horizontal, 16)
                .overlay(alignment: .topLeading) { insertionLine }
                .coordinateSpace(name: space)
                // Pointer drag like the project list: a row follows the
                // pointer to a gap, the bar shows where it lands.
                .gesture(reorderGesture)
                .onChange(of: isPressing) { _, pressing in
                    if !pressing { pressStart = nil; draggingID = nil; insertIndex = nil }
                }

                Text("Drag a row to change the order. ⊖ takes a photo out; the rest move up.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.vertical, 14)
            }
        }
        .scrollDisabled(draggingID != nil)
        .animation(nil, value: numbered.map(\.id))
        .animation(nil, value: insertIndex)
    }

    @ViewBuilder
    private var insertionLine: some View {
        if draggingID != nil, let gap = insertIndex {
            Capsule()
                .fill(Theme.accent)
                .frame(height: 3)
                .offset(y: CGFloat(gap) * Self.rowHeight - 1.5)
                .allowsHitTesting(false)
        }
    }

    private var reorderGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
            .updating($isPressing) { _, state, _ in state = true }
            .onChanged { value in
                if NSApp.currentEvent?.type == .leftMouseDown { pressStart = nil; draggingID = nil; insertIndex = nil }
                if pressStart == nil {
                    pressStart = MacArrangeMove.rowIndex(y: value.startLocation.y, rowHeight: Self.rowHeight,
                                                         count: numbered.count) ?? -1
                }
                guard let start = pressStart, numbered.indices.contains(start),
                      !MacGridClick.isClick(translation: value.translation) || draggingID != nil else { return }
                if draggingID == nil { draggingID = numbered[start].id }
                let gap = MacArrangeMove.rowSlot(y: value.location.y, rowHeight: Self.rowHeight, count: numbered.count)
                if gap != insertIndex { insertIndex = gap }
            }
            .onEnded { value in
                defer { pressStart = nil; draggingID = nil; insertIndex = nil }
                guard let id = draggingID else { return }
                let gap = MacArrangeMove.rowSlot(y: value.location.y, rowHeight: Self.rowHeight, count: numbered.count)
                guard let ids = MacArrangeMove.sequence(ids: numbered.map(\.id), moved: id, to: gap) else { return }
                library.setPostOrderSequence(ids)
            }
    }
}

private struct MacPostingOrderRow: View {
    let item: CardItem
    var onRemove: () -> Void
    @State private var image: PlatformImage?

    var body: some View {
        HStack(spacing: 12) {
            MacPostNumberBadge(number: item.postOrder ?? 0)
                .frame(minWidth: 30)
            ZStack {
                Theme.cell
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.assetLocalID == nil ? item.baseName : item.fileDate.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline.monospaced())
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if item.rating > 0 {
                    Text(String(repeating: "★", count: item.rating))
                        .font(.caption2)
                        .foregroundStyle(Theme.star)
                }
            }
            Spacer(minLength: 0)
            Button(action: onRemove) {
                Image(systemName: "minus.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Theme.reject)
                    .font(.system(size: 16))
            }
            .buttonStyle(.plain)
            .help("Take out of the order")
        }
        .padding(.vertical, 2)
        .task(id: item.id) {
            image = await ThumbnailStore.shared.thumbnail(for: item, maxPixel: 160)
        }
    }
}
