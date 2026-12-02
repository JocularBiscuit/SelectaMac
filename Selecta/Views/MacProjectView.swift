import SwiftUI
import AppKit

/// Opens one project via the shared `Library` engine (same call as iOS'
/// `openProject`) and shows its photos in a keyboard-driven grid — the
/// Mac-native equivalent of GridScreen, built for mouse + keyboard instead
/// of touch.
///
/// Actions (numbering, posting order, preview, remove from project, sort,
/// map) live on `MacProjectActions`, published as the focused scene value
/// `\.macProjectActions` so menu commands can call them; the same names are
/// mirrored as methods on this view.
struct MacProjectView: View {
    @Bindable var library: Library
    let project: ProjectRecord
    /// True right after the project was created: go straight to choosing
    /// where its photos come from (like iOS), instead of an empty grid.
    let offerAddPhotos: Bool
    /// Called once the add-photos chooser was offered, so it isn't offered
    /// again the next time this project is selected.
    let onOfferedAddPhotos: () -> Void
    /// False when the project was opened by moving through the sidebar with
    /// the keyboard: the sidebar keeps focus so ↑/↓ go on working there.
    /// Otherwise (a click, a new project) keys go to the photos at once.
    let claimsFocusOnOpen: Bool
    /// Each new value from the window (an alert or sheet of its own closed)
    /// moves keyboard focus back into the photos.
    let externalFocusRequest: Int

    @State private var actions: MacProjectActions
    /// Whether the grid / list take focus when they appear.
    @State private var contentAutofocus: Bool
    /// Each new value moves keyboard focus into the grid / list.
    @State private var focusRequest = 0

    init(
        library: Library,
        project: ProjectRecord,
        offerAddPhotos: Bool = false,
        onOfferedAddPhotos: @escaping () -> Void = {},
        claimsFocusOnOpen: Bool = true,
        externalFocusRequest: Int = 0
    ) {
        self.library = library
        self.project = project
        self.offerAddPhotos = offerAddPhotos
        self.onOfferedAddPhotos = onOfferedAddPhotos
        self.claimsFocusOnOpen = claimsFocusOnOpen
        self.externalFocusRequest = externalFocusRequest
        _actions = State(initialValue: MacProjectActions(library: library))
        _contentAutofocus = State(initialValue: claimsFocusOnOpen)
    }

    /// Live preview panel beside the photos (⌥⌘P).
    @AppStorage(MacLivePreviewKeys.isOn) private var showLivePreview = false

    @State private var showFolderImporter = false
    @State private var showAlbumBrowser = false
    /// "Add Photos to …" chooser: Photos Library or Folder / SD Card.
    @State private var showAddPhotosChooser = false
    @State private var showExport = false
    /// "Find Duplicates…" sheet; `duplicateFilter` limits it to photos just added.
    @State private var showDuplicates = false
    @State private var duplicateFilter: Set<String>?
    @State private var loupeItemID: String?
    /// Order the loupe steps through when opened from the list (which can
    /// sort by columns the Library can't); nil = the Library's order.
    @State private var loupeOrder: [String]?
    @AppStorage(SettingsKeys.projectLayout) private var layoutRaw = MacProjectLayout.grid.rawValue
    /// New value → a fresh loupe (used to jump to a photo picked on the map
    /// while the loupe is already open).
    @State private var loupeSession = UUID()
    @State private var shareCoordinator = MacShareCoordinator()
    @State private var showCreateAlbumAlert = false
    @State private var createAlbumName = "Selecta Album"
    @State private var albumResultMessage: String?
    /// Non-nil → "Name Already Used" is up for this album name.
    @State private var albumNameClash: String?

    var body: some View {
        projectBody
        .focusedSceneValue(\.macProjectFileActions, fileActions)
        // Edit ▸ Select All / Undo stay the system items (so text fields keep
        // them); the grid and loupe answer them here.
        .onCommand(#selector(NSResponder.selectAll(_:)), perform: selectAllAction)
        // ⌘Z has exactly one path: the system Edit ▸ Undo item lands here
        // (the toolbar button binds no key). While numbering it takes the
        // last number back, otherwise the last rating / flag change.
        .onCommand(Selector(("undo:")), perform: actions.canUndo ? { actions.undo() } : nil)
        .sheet(isPresented: $actions.isShowingProjectMap) {
            MacProjectMapView(
                title: project.name,
                items: library.items,
                onSelect: { id in openFromMap(id) },
                filter: MapFilter(folder: library.projectFolder)
            )
        }
        // Duplicate album name: explain, then reopen the prompt with the
        // typed name still in it.
        .alert("Name Already Used", isPresented: Binding(
            get: { albumNameClash != nil },
            set: { if !$0 { albumNameClash = nil } }
        )) {
            Button("OK", role: .cancel) {
                albumNameClash = nil
                presentAfterDismiss { showCreateAlbumAlert = true }
            }
        } message: {
            Text("An album called “\(albumNameClash ?? "")” already exists. Choose another name.")
        }
    }

    private var projectBody: some View {
        ZStack {
            MacLivePreviewSplit(title: project.name, library: library,
                                isOn: showLivePreview && canShowLivePreview) {
            Group {
                if library.isLoading {
                    ProgressView("Opening project…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if library.isSelectingFromGallery {
                    MacPickingView(library: library)
                } else if library.items.isEmpty {
                    ContentUnavailableView {
                        Label("No Photos Yet", systemImage: "photo.badge.plus")
                    } description: {
                        Text("Add photos from your Photos library, files, a folder or an SD card. You can also drop them here.")
                    } actions: {
                        HStack(spacing: 12) {
                            Button("Photos Library…") { addFromPhotos() }
                            Button("Files or Folder…") { addFromFolder() }
                        }
                        .controlSize(.large)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if layoutRaw == MacProjectLayout.list.rawValue {
                    MacListView(library: library, actions: actions, isActive: loupeItemID == nil,
                                autofocus: contentAutofocus, focusRequest: focusRequest) { id, order in
                        loupeOrder = order
                        loupeItemID = id
                    }
                } else {
                    MacGridView(library: library, actions: actions,
                                autofocus: contentAutofocus, focusRequest: focusRequest) { id in
                        loupeOrder = nil
                        loupeItemID = id
                    }
                    .background(MacThumbnailZoomKeyMonitor(isEnabled: loupeItemID == nil))
                }
            }
            }
            if let loupeItemID {
                MacLoupeView(
                    library: library,
                    itemIDs: loupeIDs,
                    currentID: loupeItemID,
                    onClose: { self.loupeItemID = nil }
                )
                .id(loupeSession)
                .transition(.identity)
            }
        }
        // Non-blocking note (e.g. sidecars couldn't be written). Floats over
        // the content so nothing shifts when it appears or goes.
        .overlay(alignment: .bottom) {
            if let note = library.infoNote {
                MacInfoNote(
                    text: note,
                    actionTitle: library.duplicateReviewIDs == nil ? nil : "Review duplicates",
                    action: { findDuplicates(only: library.duplicateReviewIDs) }
                ) { library.dismissInfoNote() }
                    .padding(.bottom, 16)
                    .transition(.opacity)
            }
        }
        .addsFiles(to: project, in: library)
        .navigationTitle(project.name)
        // Six fixed items, so nothing overflows at the minimum window width
        // and nothing moves: items only ever enable/disable, never appear.
        // Rarer actions (map, preview) sit in the "More" menu; all of them
        // are also in the menu bar.
        .toolbar {
            ToolbarItem {
                // No .keyboardShortcut: Edit ▸ Undo owns ⌘Z (see onCommand),
                // so the key can never fire twice.
                Button {
                    actions.undo()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .help(actions.isNumbering ? "Undo last number (⌘Z)" : "Undo (⌘Z)")
                .shortcutHint(actions.isNumbering ? ShortcutCatalog.undoLastNumber : ShortcutCatalog.undo,
                              alignment: .bottomTrailing, outset: 0)
                .disabled(!actions.canUndo)
            }
            ToolbarItem {
                Menu {
                    Button("From Photos Library…") { addFromPhotos() }
                    Button("From Files or Folder…") { addFromFolder() }
                } label: {
                    Label("Add Photos", systemImage: "plus.rectangle.on.folder")
                }
                .help("Add Photos")
                .disabled(library.isLoading || library.isSelectingFromGallery)
            }
            ToolbarItem {
                Button {
                    showPostingOrder()
                } label: {
                    Label("Posting Order", systemImage: "list.number")
                }
                .help("Posting Order: arrange, preview and share in order")
                .shortcutHint(ShortcutCatalog.postingOrder, alignment: .bottomTrailing, outset: 0)
                .disabled(library.isSelectingFromGallery || library.items.isEmpty)
            }
            ToolbarItem {
                Menu {
                    Button("Share Selected…") {
                        shareCoordinator.begin(selectionOrAll)
                    }
                    .disabled(library.selection.isEmpty)
                    Button("Share Numbered in Order…") {
                        shareInOrder(library.numberedItems)
                    }
                    .disabled(library.numberedItems.isEmpty)
                    Button("Create Album from Selected…") {
                        promptCreateAlbum()
                    }
                    .disabled(library.selection.isEmpty)
                    Divider()
                    Button("Export…") {
                        showExport = true
                    }
                } label: {
                    Label("Share and Export", systemImage: "square.and.arrow.up")
                }
                .help("Share and Export")
                .disabled(library.isSelectingFromGallery || library.items.isEmpty)
            }
            ToolbarItem {
                // Always present (fixed slot); the filled icon shows it is on.
                // ⌥⌘P is bound by the View menu, so it works from the grid and the list.
                Button {
                    showLivePreview.toggle()
                } label: {
                    Label("Live Preview", systemImage: "sidebar.right")
                        .symbolVariant(showLivePreview ? .fill : .none)
                }
                // No .keyboardShortcut: View ▸ Live Preview binds ⌥⌘P, so
                // the key fires once.
                .help("Live Preview beside the photos (⌥⌘P)")
                .shortcutHint(ShortcutCatalog.livePreview, alignment: .bottom)
                .disabled(!canShowLivePreview)
            }
            ToolbarItem {
                Menu {
                    Button("Project Map") { openProjectMap() }
                    Button("Preview Posts") { showPreview() }
                        .disabled(!actions.hasNumberedPhotos)
                    Divider()
                    Button("Find Duplicates…") { findDuplicates() }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .menuIndicator(.hidden)
                .help("More")
                .disabled(library.isSelectingFromGallery || library.items.isEmpty)
            }
        }
        .background(MacShareAnchor(coordinator: shareCoordinator))
        .focusedSceneValue(\.macProjectActions, actions)
        .sheet(isPresented: $actions.isShowingPostingOrder) {
            MacPostingOrderSheet(library: library, actions: actions) { items in
                shareInOrder(items)
            }
        }
        .sheet(isPresented: $actions.isShowingPreview) {
            MacPostPreviewView(
                title: project.name,
                library: library,
                startID: MacPreviewLogic.startID(cursor: actions.currentPhotoID,
                                                 numberedIDs: library.numberedItems.map(\.id))
            )
        }
        .alert(actions.removeTitle, isPresented: $actions.isConfirmingRemove) {
            Button("Remove", role: .destructive) { actions.confirmRemove() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("They stay in your Photos library or on the card. Only this project forgets them.")
        }
        .alert("Posting Order", isPresented: $actions.isShowingSetNumber) {
            TextField("Number", text: $actions.setNumberText)
            Button("Set") { actions.applySetNumber() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(actions.setNumberMessage)
        }
        .confirmationDialog("Remove all numbers in this project?", isPresented: $actions.isConfirmingClearAllNumbers) {
            Button("Clear All Numbers", role: .destructive) { actions.clearAllNumbers() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("The photos stay in the project. Only their posting numbers go.")
        }
        .onChange(of: library.isSelectingFromGallery) { _, picking in
            if picking { actions.setNumbering(false) }
        }
        // Keys go back to the photos whenever whatever had them goes away:
        // the loupe, a sheet or alert, the gallery picker, the loading
        // spinner, or the other layout (G / L).
        .onChange(of: library.isLoading) { _, loading in
            if !loading, contentAutofocus { requestContentFocus() }
        }
        .onChange(of: layoutRaw) { _, _ in requestContentFocus() }
        .onChange(of: loupeItemID == nil) { _, closed in
            // The list follows `isActive`; the grid needs asking.
            if closed { requestContentFocus() }
        }
        .onChange(of: isPresentingModal) { _, shown in
            if !shown { requestContentFocus() }
        }
        .onChange(of: externalFocusRequest) { _, _ in requestContentFocus() }
        .sheet(isPresented: $showAlbumBrowser) {
            MacAlbumBrowserView { albumID in
                openAlbum(albumID)
            }
        }
        .sheet(isPresented: $showDuplicates) {
            MacDuplicatesSheet(library: library, onlyIDs: duplicateFilter)
        }
        .sheet(isPresented: $showExport) {
            MacExportView(library: library, fixedItems: library.selection.isEmpty ? nil : selectionOrAll)
        }
        .alert("New Album", isPresented: $showCreateAlbumAlert) {
            TextField("Album name", text: $createAlbumName)
            Button("Create") { createAlbum() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Creates a new album in your Photos library (not a Shared Album) with the \(library.selection.count) selected photo\(library.selection.count == 1 ? "" : "s").")
        }
        .alert("Create Album", isPresented: Binding(
            get: { albumResultMessage != nil },
            set: { if !$0 { albumResultMessage = nil } }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(albumResultMessage ?? "")
        }
        .alert("Share", isPresented: Binding(
            get: { shareCoordinator.errorMessage != nil },
            set: { if !$0 { shareCoordinator.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(shareCoordinator.errorMessage ?? "")
        }
        .task(id: "\(project.persistentModelID.hashValue)|\(library.items.count)|\(library.isLoading)") {
            guard !library.isLoading, !library.items.isEmpty else { return }
            PreviewCache.shared.configure(screenLongSidePixels:
                (NSScreen.main.map { max($0.frame.width, $0.frame.height) } ?? 1440) * ImageSizing.currentScale)
            PreviewCache.shared.enqueue(items: library.items)
        }
        .onDisappear { PreviewCache.shared.cancelAll() }
        .task(id: project.persistentModelID) {
            library.openProject(project)
            // After the click that opened the project is fully handled.
            if claimsFocusOnOpen { requestContentFocus() }
            if offerAddPhotos {
                onOfferedAddPhotos()
                // The New Project prompt is still closing; an alert asked for
                // in the same moment would be dropped.
                presentAfterDismiss { showAddPhotosChooser = true }
            }
        }
        .confirmationDialog(
            "Add Photos to “\(project.name)”",
            isPresented: $showAddPhotosChooser
        ) {
            // Wait for the dialog to close before the next panel opens.
            Button("Photos Library…") { presentAfterDismiss(addFromPhotos) }
            Button("Files or Folder…") { presentAfterDismiss(addFromFolder) }
            Button("Not Now", role: .cancel) { }
        } message: {
            Text("Choose where the photos come from. Nothing is copied.")
        }
        .alert(
            "Couldn't open",
            isPresented: Binding(
                get: { library.loadError != nil },
                set: { if !$0 { library.loadError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(library.loadError ?? "")
        }
    }

    /// The panel needs photos in the project, not the gallery picker.
    private var canShowLivePreview: Bool {
        !library.isLoading && !library.isSelectingFromGallery && !library.items.isEmpty
    }

    /// True while any sheet, alert, dialog or panel of this project is up
    /// (or the gallery picker replaces the photos).
    private var isPresentingModal: Bool {
        actions.isShowingProjectMap || actions.isShowingPostingOrder || actions.isShowingPreview
            || actions.isConfirmingRemove || actions.isShowingSetNumber || actions.isConfirmingClearAllNumbers
            || showFolderImporter || showAlbumBrowser || showAddPhotosChooser || showExport || showDuplicates
            || showCreateAlbumAlert || albumResultMessage != nil || albumNameClash != nil
            || shareCoordinator.errorMessage != nil || library.loadError != nil
            || library.isSelectingFromGallery
    }

    /// Moves keyboard focus into the grid / list. Never while the loupe is
    /// open: it holds focus itself, and the grid underneath must not take it.
    private func requestContentFocus() {
        contentAutofocus = true
        guard loupeItemID == nil else { return }
        focusRequest &+= 1
    }

    /// The loupe's photos: the list's order when it opened the loupe (still
    /// limited to what the filters show), else the Library's.
    private var loupeIDs: [String] {
        let visible = library.filteredItems.map(\.id)
        guard let loupeOrder else { return visible }
        let shown = Set(visible)
        return loupeOrder.filter { shown.contains($0) }
    }

    // MARK: Named actions (mirrors of MacProjectActions, for callers that
    // hold the view rather than the focused value)

    func toggleNumbering() { actions.toggleNumbering() }
    func showPostingOrder() { actions.showPostingOrder() }
    func showPreview() { actions.showPreview() }
    func removeSelectionFromProject() { actions.removeSelectionFromProject() }
    func setNumberForSelection() { actions.setNumberForSelection() }
    func setSort(_ key: SortKey) { actions.setSort(key) }
    /// Shows this project's located photos; clicking one opens it.
    func openProjectMap() { actions.openProjectMap() }

    // MARK: Menu bar hooks

    /// File-menu actions of this project (nil = unavailable right now).
    private var fileActions: MacProjectFileActions {
        let idle = !library.isLoading && !library.isSelectingFromGallery
        let hasItems = idle && !library.items.isEmpty
        let hasSelection = hasItems && !library.selection.isEmpty
        return MacProjectFileActions(
            addFromFolder: idle ? { addFromFolder() } : nil,
            addFromPhotos: idle ? { addFromPhotos() } : nil,
            export: hasItems ? { showExport = true } : nil,
            share: hasSelection ? { shareCoordinator.begin(selectionOrAll) } : nil,
            shareNumbered: hasItems && !library.numberedItems.isEmpty ? { shareInOrder(library.numberedItems) } : nil,
            createAlbum: hasSelection ? { promptCreateAlbum() } : nil,
            findDuplicates: hasItems ? { findDuplicates() } : nil
        )
    }

    /// Opens the duplicates sheet for the whole project, or only for the
    /// photos just added (`only`).
    private func findDuplicates(only ids: Set<String>? = nil) {
        duplicateFilter = ids
        showDuplicates = true
    }

    // MARK: Adding photos (toolbar, empty state, chooser and File menu)

    /// Pick a folder or SD card; `beginAddingPhotos` runs once one is chosen.
    /// A single folder opens for browsing and selecting (as before); files,
    /// several items or a mix are added to the project right away.
    private func addFromFolder() {
        guard !showFolderImporter else { return }
        showFolderImporter = true
        Task {
            let urls = await MacAddFiles.chooseFilesOrFolders()
            showFolderImporter = false
            guard let urls, !urls.isEmpty else { return }
            if urls.count == 1, let folder = urls.first, MacAddFiles.isFolder(folder) {
                library.beginAddingPhotos(to: project)
                library.openCard(pickedURL: folder)
            } else {
                await library.addFiles(urls, to: project)
            }
        }
    }

    /// Browse the Photos library to select photos for this project.
    private func addFromPhotos() {
        library.beginAddingPhotos(to: project)
        showAlbumBrowser = true
    }

    /// ⌘A in the grid (not in the loupe, not while numbering).
    private var selectAllAction: (() -> Void)? {
        guard loupeItemID == nil, !actions.isNumbering, !library.isLoading else { return nil }
        return { library.selection = Set(library.filteredItems.map(\.id)) }
    }

    /// A pin was clicked on the project map: show that photo in the loupe,
    /// first clearing grid filters (then the folder) if they hide it.
    private func openFromMap(_ id: String) {
        guard library.item(id: id) != nil else { return }
        if !library.filteredItems.contains(where: { $0.id == id }) { library.clearFilters() }
        if !library.filteredItems.contains(where: { $0.id == id }) { library.projectFolder = .all }
        actions.setNumbering(false)
        loupeOrder = nil
        loupeItemID = id
        loupeSession = UUID()
    }

    /// SwiftUI can drop an alert requested in the same tick the previous one
    /// dismisses; a short delay lets the dismissal finish first.
    private func presentAfterDismiss(_ action: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: action)
    }

    /// Shares photos as files in posting order through the Mac share picker.
    private func shareInOrder(_ items: [CardItem]) {
        shareCoordinator.begin(items.sorted { ($0.postOrder ?? .max) < ($1.postOrder ?? .max) })
    }

    private var selectionOrAll: [CardItem] {
        library.items.filter { library.selection.contains($0.id) }
    }

    private func openAlbum(_ albumID: String) {
        Task {
            let result = await PhotoLibrarySource.shared.loadItems(albumID: albumID)
            guard !result.items.isEmpty else {
                library.loadError = "That album is empty or couldn't be loaded from your Photos library."
                return
            }
            library.openPhotoAlbum(albumID: albumID, title: result.title, items: result.items)
        }
    }

    private func promptCreateAlbum() {
        createAlbumName = project.name
        showCreateAlbumAlert = true
    }

    private func createAlbum() {
        let name = createAlbumName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if MacAlbumNames.isTaken(name) {
            // createAlbumName keeps the typed text for the reopened prompt.
            presentAfterDismiss { albumNameClash = name }
            return
        }
        let items = selectionOrAll
        Task {
            do {
                let (added, failed) = try await PhotosSaver.createAlbum(named: name, from: items)
                albumResultMessage = failed == 0
                    ? "Added \(added) photo\(added == 1 ? "" : "s") to “\(name)”."
                    : "Added \(added) to “\(name)” — \(failed) couldn't be added."
            } catch {
                albumResultMessage = "Couldn't create the album: \(error.localizedDescription)"
            }
        }
    }
}

// MARK: - Focused File-menu actions

/// File-menu actions of the open project, published as a focused scene value
/// for `SelectaCommands`. Nil closures are unavailable right now.
struct MacProjectFileActions {
    var addFromFolder: (() -> Void)?
    var addFromPhotos: (() -> Void)?
    var export: (() -> Void)?
    var share: (() -> Void)?
    var shareNumbered: (() -> Void)?
    var createAlbum: (() -> Void)?
    var findDuplicates: (() -> Void)?
}

private struct MacProjectFileActionsKey: FocusedValueKey {
    typealias Value = MacProjectFileActions
}

extension FocusedValues {
    var macProjectFileActions: MacProjectFileActions? {
        get { self[MacProjectFileActionsKey.self] }
        set { self[MacProjectFileActionsKey.self] = newValue }
    }
}

/// Small dismissible note shown over the project content. Hides itself
/// after a few seconds; never blocks input to the grid underneath.
struct MacInfoNote: View {
    let text: String
    /// Optional button after the text (e.g. "Review duplicates").
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
            Text(text)
                .font(.callout)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle) {
                    action()
                    onDismiss()
                }
                .controlSize(.small)
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.5))
        .task(id: text) {
            try? await Task.sleep(nanoseconds: actionTitle == nil ? 8_000_000_000 : 20_000_000_000)
            if !Task.isCancelled { onDismiss() }
        }
    }
}
