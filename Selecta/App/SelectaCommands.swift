import SwiftUI
import AppKit

/// The menu bar. Every item calls the same named actions the on-screen
/// buttons use, reached through focused scene values:
///
/// - `\.macProjectOverviewActions` (MacRootView): projects, all-projects map
/// - `\.macProjectActions` (MacProjectView): numbering, posting order, sort…
/// - `\.macProjectFileActions` (MacProjectView): add photos, export, share
/// - `\.macLoupeActions` (MacLoupeView): the photo shown full size
///
/// An item is disabled when its value or closure is nil. Titles and key
/// equivalents come from `ShortcutCatalog`. Bare keys (P, X, 0–5 …) stay with
/// the views' `onKeyPress` and only appear as hints here, see `ShortcutEntry`.
@MainActor
struct SelectaCommands: Commands {
    @FocusedValue(\.macProjectOverviewActions) private var overview
    @FocusedValue(\.macProjectActions) private var project
    @FocusedValue(\.macProjectFileActions) private var files
    @FocusedValue(\.macLoupeActions) private var loupe
    @Environment(\.openWindow) private var openWindow
    @AppStorage(SettingsKeys.projectLayout) private var layoutRaw = MacProjectLayout.grid.rawValue
    @AppStorage(MacLivePreviewKeys.isOn) private var livePreviewOn = false

    var body: some Commands {
        fileMenu
        editMenu
        viewMenu
        photoMenu
        helpMenu
    }

    // MARK: File

    @CommandsBuilder
    private var fileMenu: some Commands {
        CommandGroup(replacing: .newItem) {
            item(ShortcutCatalog.newProject, overview?.newProject)
            Button("Rename Project…") { run(overview?.renameSelectedProject) }
                .disabled(overview?.renameSelectedProject == nil)
            // No shortcut: deleting a project should never be one keypress away.
            Button("Delete Project…") { run(overview?.deleteSelectedProject) }
                .disabled(overview?.deleteSelectedProject == nil)
            Divider()
            Button("Add Photos from Files or Folder…") { run(files?.addFromFolder) }
                .disabled(files?.addFromFolder == nil)
            Button("Add Photos from Photos Library…") { run(files?.addFromPhotos) }
                .disabled(files?.addFromPhotos == nil)
            // No shortcut: it opens a sheet that can take photos out of the project.
            Button("Find Duplicates…") { run(files?.findDuplicates) }
                .disabled(files?.findDuplicates == nil)
        }
        CommandGroup(replacing: .importExport) {
            Button("Export…") { run(loupe?.export ?? files?.export) }
                .disabled((loupe?.export ?? files?.export) == nil)
            Button("Share…") { run(loupe?.share ?? files?.share) }
                .disabled((loupe?.share ?? files?.share) == nil)
            Button("Share Numbered in Order…") { run(files?.shareNumbered) }
                .disabled(loupe != nil || files?.shareNumbered == nil)
            Button("Create Album…") { run(loupe?.createAlbum ?? files?.createAlbum) }
                .disabled((loupe?.createAlbum ?? files?.createAlbum) == nil)
        }
    }

    // MARK: Edit

    /// Undo (⌘Z) and Select All (⌘A) stay the system items so text fields
    /// keep them; MacProjectView answers them with `onCommand`.
    @CommandsBuilder
    private var editMenu: some Commands {
        CommandGroup(after: .pasteboard) {
            item(ShortcutCatalog.deselectAll, deselectAll)
            Divider()
            item(ShortcutCatalog.removeFromProject, removeFromProject, fallback: #selector(NSResponder.deleteToBeginningOfLine(_:)))
        }
    }

    private var deselectAll: (() -> Void)? {
        guard let library = project?.library, !library.selection.isEmpty, loupe == nil else { return nil }
        return { library.selection.removeAll() }
    }

    /// The loupe's photo when it is open, else the grid selection. With no
    /// selection the item is disabled and ⌘⌫ falls through to the grid,
    /// which removes the focused photo.
    private var removeFromProject: (() -> Void)? {
        if let loupe { return loupe.removeFromProject }
        guard let project, project.isInProject, !project.library.selection.isEmpty else { return nil }
        return { project.removeSelectionFromProject() }
    }

    // MARK: View

    @CommandsBuilder
    private var viewMenu: some Commands {
        CommandGroup(before: .toolbar) {
            item(ShortcutCatalog.showAll, folder(.all))
            item(ShortcutCatalog.showPicks, folder(.picks))
            item(ShortcutCatalog.showNotPicks, folder(.notPicks))
            item(ShortcutCatalog.showRejects, folder(.rejects))
            item(ShortcutCatalog.showNumbered, folder(.numbered))
            Divider()
            layoutItem(ShortcutCatalog.asGrid, .grid)
            layoutItem(ShortcutCatalog.asList, .list)
            Divider()
            item(ShortcutCatalog.largerThumbnails, thumbnailZoom(1))
            item(ShortcutCatalog.smallerThumbnails, thumbnailZoom(-1))
            Divider()
            item(ShortcutCatalog.numbering, numberingToggle,
                 title: project?.isNumbering == true ? "Stop Numbering" : ShortcutCatalog.numbering.title)
            item(ShortcutCatalog.postingOrder, gridProject.map { p in { p.showPostingOrder() } })
            item(ShortcutCatalog.preview, gridProject.flatMap { p in p.hasNumberedPhotos ? { p.showPreview() } : nil })
            item(ShortcutCatalog.livePreview, gridProject.flatMap { p in
                p.library.items.isEmpty ? nil : { livePreviewOn.toggle() }
            }, title: livePreviewOn ? "Hide Live Preview" : "Live Preview")
            Divider()
            item(ShortcutCatalog.projectMap, projectMap)
            item(ShortcutCatalog.allProjectsMap, overview?.showAllProjectsMap)
            Divider()
            sortMenu
            projectSortMenu
            Divider()
        }
    }

    /// The open project, unless photos are being picked from a source.
    private var gridProject: MacProjectActions? {
        guard let project, project.isInProject, !project.library.isSelectingFromGallery else { return nil }
        return project
    }

    private func folder(_ folder: Library.ProjectFolder) -> (() -> Void)? {
        guard let project = gridProject else { return nil }
        return { project.setFolder(folder) }
    }

    /// Grid / List switch: in a project with photos, not while the loupe
    /// is open.
    private func layout(_ layout: MacProjectLayout) -> (() -> Void)? {
        guard let project = gridProject, loupe == nil, !project.library.items.isEmpty else { return nil }
        return { project.setLayout(layout) }
    }

    /// "As Grid" / "As List" with a check on the active one.
    private func layoutItem(_ entry: ShortcutEntry, _ value: MacProjectLayout) -> some View {
        let action = layout(value)
        return Toggle(entry.menuTitle, isOn: Binding(
            get: { layoutRaw == value.rawValue },
            set: { _ in run(action) }
        ))
        .shortcut(entry)
        .disabled(action == nil)
    }

    /// Thumbnail zoom acts on the grid, so not while the loupe is open.
    /// Typed keys are caught first by `MacThumbnailZoomKeyMonitor` (which
    /// also handles ⌘= on US); this item covers clicks and shows ⌘+ / ⌘-.
    private func thumbnailZoom(_ steps: Int) -> (() -> Void)? {
        guard let project = gridProject, loupe == nil, !project.library.items.isEmpty else { return nil }
        return { MacThumbnailZoom.zoom(steps) }
    }

    /// Numbering is a grid mode: off while the loupe is open.
    private var numberingToggle: (() -> Void)? {
        guard let project = gridProject, loupe == nil else { return nil }
        return { project.toggleNumbering() }
    }

    /// In the loupe the map jumps the loupe to the clicked photo.
    private var projectMap: (() -> Void)? {
        if let open = loupe?.openProjectMap { return open }
        guard let project = gridProject, !project.library.items.isEmpty else { return nil }
        return { project.openProjectMap() }
    }

    @ViewBuilder
    private var sortMenu: some View {
        Menu("Sort Photos By") {
            if let project {
                Picker("Sort Photos By", selection: Binding(
                    get: { project.library.sortKey },
                    set: { key in perform { project.setSort(key) } }
                )) {
                    ForEach(project.sortKeys) { key in
                        Text(MacProjectActions.title(for: key)).tag(key)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Divider()
                Button(project.library.sortAscending ? "Descending" : "Ascending") {
                    perform { project.toggleSortDirection() }
                }
            }
        }
        .disabled(project == nil || project?.library.isSelectingFromGallery == true)
    }

    @ViewBuilder
    private var projectSortMenu: some View {
        Menu("Sort Projects By") {
            if let overview {
                Picker("Sort Projects By", selection: Binding(
                    get: { overview.projectSort },
                    set: { sort in perform { overview.setProjectSort(sort) } }
                )) {
                    ForEach(ProjectSort.allCases) { sort in
                        Text(sort.rawValue).tag(sort)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
        .disabled(overview == nil)
    }

    // MARK: Photo

    @CommandsBuilder
    private var photoMenu: some Commands {
        CommandMenu("Photo") {
            item(ShortcutCatalog.nextPhoto, loupe?.next)
            item(ShortcutCatalog.previousPhoto, loupe?.previous)
            Divider()
            Menu("Rating") {
                ForEach(0...5, id: \.self) { stars in
                    Button(ShortcutCatalog.ratingTitle(stars)) { run(rate(stars)) }
                        .disabled(rate(stars) == nil)
                }
            }
            .disabled(rate(0) == nil)
            item(ShortcutCatalog.pick, flag(.pick))
            item(ShortcutCatalog.reject, flag(.reject))
            item(ShortcutCatalog.unflag, flag(.none))
            Menu("Color Label") {
                ForEach(ColorLabel.allCases) { label in
                    Button(ShortcutCatalog.labelTitle(label)) { run(colorLabel(label)) }
                        .disabled(colorLabel(label) == nil)
                }
            }
            .disabled(colorLabel(.red) == nil)
            Divider()
            item(ShortcutCatalog.toggleNumber, toggleNumber)
            item(ShortcutCatalog.numberSelection, numberSelection)
            item(ShortcutCatalog.moveNumber, moveNumber(-1), title: "Move Number Earlier", keys: "⌥←")
            item(ShortcutCatalog.moveNumber, moveNumber(1), title: "Move Number Later", keys: "⌥→")
            item(ShortcutCatalog.setNumber, setNumber)
            Button("Clear Number") { run(clearNumber) }
                .disabled(clearNumber == nil)
            Divider()
            item(ShortcutCatalog.info, loupe?.toggleInfo)
            item(ShortcutCatalog.details, loupe?.toggleDetails)
            item(ShortcutCatalog.zoom, loupe?.toggleZoom)
            item(ShortcutCatalog.filmstrip, loupe?.toggleFilmstrip)
            item(ShortcutCatalog.histogram, loupe?.toggleHistogram)
        }
    }

    /// Selected photos in the grid (nil when nothing is selected).
    private var gridSelection: GridSelection? {
        guard loupe == nil, let library = project?.library, !library.selection.isEmpty else { return nil }
        return GridSelection(library: library, ids: library.selection)
    }

    private struct GridSelection {
        let library: Library
        let ids: Set<String>
    }

    private func rate(_ stars: Int) -> (() -> Void)? {
        if let loupe { return { loupe.setRating(stars) } }
        guard let grid = gridSelection else { return nil }
        return { grid.library.batchSetRating(stars, ids: grid.ids) }
    }

    private func flag(_ flag: Flag) -> (() -> Void)? {
        if let loupe {
            switch flag {
            case .pick: return loupe.pick
            case .reject: return loupe.reject
            case .none: return loupe.unflag
            }
        }
        guard let grid = gridSelection else { return nil }
        return { grid.library.batchToggleFlag(flag, ids: grid.ids) }
    }

    private func colorLabel(_ label: ColorLabel) -> (() -> Void)? {
        if let loupe { return { loupe.setLabel(label) } }
        guard let grid = gridSelection else { return nil }
        // Same toggle as the loupe: all already carrying it → clear.
        let allHaveIt = grid.ids.allSatisfy { grid.library.item(id: $0)?.label == label }
        return { grid.library.batchSetLabel(allHaveIt ? nil : label, ids: grid.ids) }
    }

    private var setNumber: (() -> Void)? {
        if let loupe { return loupe.setNumber }
        guard let project = gridProject, !project.library.selection.isEmpty else { return nil }
        return { project.setNumberForSelection() }
    }

    /// N: the current photo (the loupe's, else the grid / list cursor).
    private var toggleNumber: (() -> Void)? {
        if let toggle = loupe?.toggleNumber { return toggle }
        guard loupe == nil, let project = gridProject, project.currentPhotoID != nil else { return nil }
        return { project.toggleNumberAtCursor() }
    }

    private var numberSelection: (() -> Void)? {
        guard loupe == nil, let project = gridProject, !project.library.selection.isEmpty else { return nil }
        return { project.numberSelectionInOrder() }
    }

    private func moveNumber(_ delta: Int) -> (() -> Void)? {
        if let loupe { return loupe.moveNumber.map { move in { move(delta) } } }
        guard let project = gridProject, let id = project.currentPhotoID,
              project.library.item(id: id)?.postOrder != nil else { return nil }
        return { project.moveNumber(id: id, by: delta) }
    }

    private var clearNumber: (() -> Void)? {
        if let loupe { return loupe.clearNumber }
        guard let project = gridProject, project.hasNumber(project.library.orderedSelection) else { return nil }
        return { project.clearNumbersForSelection() }
    }

    // MARK: Help

    @CommandsBuilder
    private var helpMenu: some Commands {
        CommandGroup(replacing: .help) {
            Button(ShortcutCatalog.shortcuts.title) { openWindow(id: MacShortcutsSheet.windowID) }
                .shortcut(ShortcutCatalog.shortcuts)
        }
    }

    // MARK: Helpers

    /// A menu item for a catalog entry: catalog title (with the key hint for
    /// view keys), the entry's key equivalent, disabled when `action` is nil.
    /// `fallback` is sent to the text field instead while one is being
    /// edited (e.g. ⌘⌫ deletes to the line start there).
    private func item(
        _ entry: ShortcutEntry,
        _ action: (() -> Void)?,
        title: String? = nil,
        keys: String? = nil,
        fallback: Selector? = nil
    ) -> some View {
        let label = title.map { entry.key == nil ? "\($0) (\(keys ?? entry.keys))" : $0 } ?? entry.menuTitle
        return Button(label) { run(action, fallback: fallback) }
            .shortcut(entry)
            .disabled(action == nil)
    }

    private func run(_ action: (() -> Void)?, fallback: Selector? = nil) {
        guard let action else { return }
        if CommandGate.isEditingText {
            if let fallback { NSApp.sendAction(fallback, to: nil, from: nil) }
            return
        }
        guard !CommandGate.isSheetInFront else { return }
        action()
    }

    private func perform(_ action: () -> Void) {
        guard !CommandGate.isEditingText, !CommandGate.isSheetInFront else { return }
        action()
    }
}

/// When menu commands must stand down. Menu key equivalents reach the menu
/// bar before the focused view, so without this ⌘⌫ in a rename field would
/// remove photos, and ⇧⌘M would stack a map on top of an open sheet.
@MainActor
enum CommandGate {
    /// A text field or text view has keyboard focus.
    static var isEditingText: Bool {
        NSApp.keyWindow?.firstResponder is NSText
    }

    /// An alert or sheet is in front of the main window.
    static var isSheetInFront: Bool {
        guard let window = NSApp.keyWindow else { return false }
        return window.sheetParent != nil || window.attachedSheet != nil
    }
}
