import SwiftUI

/// One keyboard shortcut as the user sees it.
///
/// Two kinds:
/// - **Menu shortcuts** (`key` set): the menu item owns the key equivalent
///   (`.keyboardShortcut`), so the shortcut works from anywhere in the window
///   and shows natively on the right of the menu item.
/// - **View keys** (`key` nil): bare keys (P, X, 0–5, arrows, Space, Esc …)
///   handled by the focused grid / loupe / preview via `onKeyPress`. Menus
///   show them as a hint in the title ("Pick (P)") but never bind them, so a
///   key can't fire twice and typing in a text field never triggers a photo
///   action (text fields take the key before any view handler sees it).
struct ShortcutEntry: Identifiable {
    let title: String
    let key: KeyEquivalent?
    let modifiers: EventModifiers
    /// Display text for view keys ("P", "0–5", "←/→"). Menu shortcuts derive
    /// theirs from `key` + `modifiers`.
    private let viewKeys: String?

    var id: String { title + "|" + keys }

    /// Menu shortcut, bound by the menu item.
    init(_ title: String, _ key: KeyEquivalent, _ modifiers: EventModifiers = .command) {
        self.title = title
        self.key = key
        self.modifiers = modifiers
        self.viewKeys = nil
    }

    /// View key, handled by the focused view (shown, never bound).
    init(_ title: String, keys: String) {
        self.title = title
        self.key = nil
        self.modifiers = []
        self.viewKeys = keys
    }

    var keyboardShortcut: KeyboardShortcut? {
        key.map { KeyboardShortcut($0, modifiers: modifiers) }
    }

    /// "⇧⌘N", "⌘⌫", "P", "0–5".
    var keys: String {
        if let viewKeys { return viewKeys }
        guard let key else { return "" }
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + Self.glyph(key)
    }

    /// Menu title for a view key: "Pick (P)". Menu shortcuts keep the plain
    /// title (the system draws their keys).
    var menuTitle: String {
        key == nil ? "\(title) (\(keys))" : title
    }

    private static func glyph(_ key: KeyEquivalent) -> String {
        switch key {
        case .delete: return "⌫"
        case .deleteForward: return "⌦"
        case .return: return "↩"
        case .escape: return "Esc"
        case .space: return "Space"
        case .leftArrow: return "←"
        case .rightArrow: return "→"
        case .upArrow: return "↑"
        case .downArrow: return "↓"
        default: return String(key.character).uppercased()
        }
    }
}

extension View {
    /// Binds the entry's menu shortcut, if it has one.
    @ViewBuilder
    func shortcut(_ entry: ShortcutEntry) -> some View {
        if let shortcut = entry.keyboardShortcut {
            keyboardShortcut(shortcut)
        } else {
            self
        }
    }
}

/// Every keyboard shortcut in the app, in one table. Menu shortcuts use
/// letters, digits or named keys only, never punctuation, so they work on
/// any keyboard layout (see `ShortcutCatalogTests`). The only exception is
/// thumbnail zoom (⌘+ / ⌘-), listed in `layoutExceptions`. The menu bar
/// (`SelectaCommands`) takes its titles and key equivalents from here and
/// the Keyboard Shortcuts window (`MacShortcutsSheet`) lists `groups`.
enum ShortcutCatalog {
    // MARK: Projects
    static let newProject = ShortcutEntry("New Project", "n")
    /// ⇧⌘K, not ⌘/: "/" sits on a different key per layout (⇧7 on German),
    /// so ⌘/ can't be typed reliably there. Letter keys sit in the same place
    /// on US and German (QWERTZ only swaps Y and Z), so K works on both.
    static let shortcuts = ShortcutEntry("Keyboard Shortcuts", "k", [.command, .shift])

    // MARK: Grid
    static let moveFocus = ShortcutEntry("Move", keys: "← ↑ → ↓")
    static let extendSelection = ShortcutEntry("Extend selection", keys: "⇧ + arrows")
    static let openLoupe = ShortcutEntry("Open current photo", keys: "Return / Space")
    static let selectAll = ShortcutEntry("Select All", "a")
    static let deselectAll = ShortcutEntry("Deselect All", "a", [.command, .shift])
    static let clearSelection = ShortcutEntry("Clear selection", keys: "Esc")
    static let undo = ShortcutEntry("Undo", "z")
    static let removeFromProject = ShortcutEntry("Remove from Project…", .delete)
    static let showAll = ShortcutEntry("Show All", "1")
    static let showPicks = ShortcutEntry("Show Picks", "2")
    static let showNotPicks = ShortcutEntry("Show Not Picks", "3")
    static let showRejects = ShortcutEntry("Show Rejects", "4")
    static let showNumbered = ShortcutEntry("Show Numbered", "5")
    /// ⌘+ / ⌘- are the one exception to "no punctuation" (see
    /// `layoutExceptions`): every Mac app zooms with them, and
    /// `MacThumbnailZoom.steps(characters:keyCode:modifiers:)` matches them
    /// by the typed character, so ⌘+ works on German (own + key), ⌘= and
    /// ⇧⌘= on US, and the keypad + / - everywhere.
    static let largerThumbnails = ShortcutEntry("Larger Thumbnails", "+")
    static let smallerThumbnails = ShortcutEntry("Smaller Thumbnails", "-")
    /// ⌘C is the system Edit ▸ Copy (`onCopyCommand`), so it is shown here,
    /// never bound by a menu item of ours.
    static let copyOriginals = ShortcutEntry("Copy original files", keys: "⌘C")
    /// ⌥ at mouse-down on a photo, then drag: grid and list. Wins over
    /// drag-select and drag-to-renumber for that press.
    static let dragOut = ShortcutEntry("Drag originals out (Finder, Mail …)", keys: "⌥ + drag")
    static let pinchThumbnails = ShortcutEntry("Thumbnail size", keys: "Pinch")

    // MARK: Grid / List
    /// ⌥⌘1 / ⌥⌘2: digits sit in the same place on US and German, and ⌘1–4
    /// already pick the project folder tabs.
    static let asGrid = ShortcutEntry("As Grid", "1", [.command, .option])
    static let asList = ShortcutEntry("As List", "2", [.command, .option])
    /// Bare keys in the focused grid / list (Lightroom's G for grid).
    static let gridListKeys = ShortcutEntry("Grid / List", keys: "G / L")
    /// The two halves of `gridListKeys`, for the hints on the switch.
    static let gridKey = ShortcutEntry("Grid", keys: "G")
    static let listKey = ShortcutEntry("List", keys: "L")
    static let listMove = ShortcutEntry("Move in list", keys: "↑ ↓ ← →")
    static let listExtend = ShortcutEntry("Extend selection", keys: "⇧ + ↑ / ↓")
    static let listSort = ShortcutEntry("Sort by column", keys: "Click header")

    // MARK: Photo (grid or list selection, or the photo in the loupe)
    static let rate = ShortcutEntry("Rating", keys: "0–5")
    static let pick = ShortcutEntry("Pick", keys: "P")
    static let reject = ShortcutEntry("Reject", keys: "X")
    static let unflag = ShortcutEntry("Unflag", keys: "U")
    static let colorLabel = ShortcutEntry("Color label", keys: "6–9")
    static let nextPhoto = ShortcutEntry("Next Photo", keys: "→")
    static let previousPhoto = ShortcutEntry("Previous Photo", keys: "←")
    static let info = ShortcutEntry("Info Overlay", keys: "I")
    static let details = ShortcutEntry("Details", "i")
    static let zoom = ShortcutEntry("Zoom Fit / 100%", keys: "Z")
    static let filmstrip = ShortcutEntry("Filmstrip", keys: "F")
    static let histogram = ShortcutEntry("Histogram", keys: "H")
    static let loupeRemove = ShortcutEntry("Remove from project (loupe)", keys: "⌫")
    static let closeLoupe = ShortcutEntry("Close photo / details", keys: "Esc")

    // MARK: Numbering
    static let numbering = ShortcutEntry("Numbering Mode", "n", [.command, .shift])
    static let setNumber = ShortcutEntry("Set Number…", "n", [.command, .option])
    static let postingOrder = ShortcutEntry("Posting Order", "o", [.command, .shift])
    static let stopNumbering = ShortcutEntry("Stop numbering", keys: "Esc")
    /// Bare keys, in grid, list and loupe, numbering mode on or off. They act
    /// on the current photo (the keyboard cursor), see `MacCursor`.
    static let toggleNumber = ShortcutEntry("Add / remove number", keys: "N")
    static let numberSelection = ShortcutEntry("Number selection in click order", keys: "⇧N")
    static let moveNumber = ShortcutEntry("Move number earlier / later", keys: "⌥← / ⌥→")
    static let moveNumberList = ShortcutEntry("Move number earlier / later (list)", keys: "⌥↑ / ⌥↓")
    /// The one sentence that explains numbering mode (footer bar, cheat sheet
    /// and hover help use it): a click adds, another click removes.
    static let numberingFlow = "click to add, click again to remove · Esc done"
    static let clickNumber = ShortcutEntry("Click: add next number / remove it (numbering mode)", keys: "Click")
    /// Numbering mode only. Digits type a number instead of setting stars.
    static let typeNumber = ShortcutEntry("Type a place, others shift later (numbering mode)", keys: "0–9")
    static let applyNumber = ShortcutEntry("Apply / cancel typed number", keys: "Return / Esc")
    /// ⌘Z while numbering. Shown, not bound: Edit ▸ Undo owns ⌘Z and
    /// `MacProjectActions.undo()` routes it to the last number here.
    static let undoLastNumber = ShortcutEntry("Undo last number (while numbering)", keys: "⌘Z")

    // MARK: Preview
    static let preview = ShortcutEntry("Preview", "p", [.command, .shift])
    static let livePreview = ShortcutEntry("Live Preview", "p", [.command, .option])
    static let previewMove = ShortcutEntry("Move earlier / later in preview", keys: "⌥← / ⌥→")
    static let previewDragReorder = ShortcutEntry("Drag to reorder (grid preview)", keys: "Drag")
    static let previewStep = ShortcutEntry("Step story / page post", keys: "← / →")
    static let previewPause = ShortcutEntry("Pause story", keys: "Space")
    static let previewStory = ShortcutEntry("Story", keys: "S")
    static let previewPost = ShortcutEntry("Post", keys: "P")
    static let previewGrid = ShortcutEntry("Grid", keys: "G")
    static let closeSheet = ShortcutEntry("Close", keys: "Esc")

    // MARK: Maps
    static let projectMap = ShortcutEntry("Project Map", "m", [.command, .shift])
    static let allProjectsMap = ShortcutEntry("All-Projects Map", "m", [.command, .shift, .option])

    /// Punctuation shortcuts allowed despite the layout rule, because a key
    /// monitor matches them by character on every layout (see
    /// `largerThumbnails`). The menu item alone would miss ⌘= on US.
    static var layoutExceptions: [ShortcutEntry] { [largerThumbnails, smallerThumbnails] }

    /// Rating hint for one value ("3 Stars (3)").
    static func ratingTitle(_ stars: Int) -> String {
        let name = stars == 0 ? "No Rating" : "\(stars) Star\(stars == 1 ? "" : "s")"
        return "\(name) (\(stars))"
    }

    /// One rating key ("3"), for the hint on each star button.
    static func rating(_ stars: Int) -> ShortcutEntry {
        ShortcutEntry(ratingTitle(stars), keys: "\(stars)")
    }

    /// One color-label key ("6"); nil for labels without a key.
    static func label(_ label: ColorLabel) -> ShortcutEntry? {
        labelKey(label).map { ShortcutEntry(labelTitle(label), keys: "\($0)") }
    }

    /// The preview sheet's key for a mode (S / P / G).
    static func previewMode(_ mode: MacPostPreviewView.Mode) -> ShortcutEntry {
        switch mode {
        case .story: return previewStory
        case .post: return previewPost
        case .grid: return previewGrid
        }
    }

    /// Color-label hint ("Red (6)"); labels without a key show no hint.
    static func labelTitle(_ label: ColorLabel) -> String {
        guard let key = labelKey(label) else { return label.rawValue }
        return "\(label.rawValue) (\(key))"
    }

    /// The loupe's bare key for a color label (6–9).
    static func labelKey(_ label: ColorLabel) -> Int? {
        switch label {
        case .red: return 6
        case .yellow: return 7
        case .green: return 8
        case .blue: return 9
        case .purple: return nil
        }
    }

    enum Group: String, CaseIterable, Identifiable {
        case projects = "Projects"
        case grid = "Grid"
        case list = "List"
        case photo = "Photo"
        case numbering = "Numbering"
        case preview = "Preview"
        case maps = "Maps"
        var id: String { rawValue }
    }

    static func entries(_ group: Group) -> [ShortcutEntry] {
        switch group {
        case .projects:
            return [newProject, shortcuts]
        case .grid:
            return [moveFocus, extendSelection, openLoupe, toggleNumber, numberSelection, moveNumber, selectAll, deselectAll, clearSelection,
                    undo, removeFromProject, showAll, showPicks, showNotPicks, showRejects, showNumbered,
                    largerThumbnails, smallerThumbnails, pinchThumbnails, copyOriginals, dragOut]
        case .list:
            return [asGrid, asList, gridListKeys, listMove, listExtend, openLoupe, toggleNumber, numberSelection, moveNumber, moveNumberList, listSort, copyOriginals, dragOut]
        case .photo:
            return [rate, pick, reject, unflag, colorLabel, nextPhoto, previousPhoto,
                    toggleNumber, moveNumber,
                    info, details, zoom, filmstrip, histogram, loupeRemove, closeLoupe, copyOriginals]
        case .numbering:
            return [numbering, clickNumber, typeNumber, applyNumber, toggleNumber, numberSelection, moveNumber, moveNumberList,
                    setNumber, postingOrder, undoLastNumber, stopNumbering]
        case .preview:
            return [preview, livePreview, previewMove, previewDragReorder, previewStory, previewPost, previewGrid, previewStep, previewPause, closeSheet]
        case .maps:
            return [projectMap, allProjectsMap, closeSheet]
        }
    }
}
