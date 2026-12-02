import SwiftUI

// Pure logic behind the project list view (Bridge-style "List" layout):
// layout choice, columns, cell text, local sorting and the bare photo keys
// shared with the grid. Kept free of view state so it is unit-tested.

// MARK: - Grid / List layout

/// How a project shows its photos. Stored in `SettingsKeys.projectLayout`,
/// so the choice survives relaunches and is the same for every project.
enum MacProjectLayout: String, CaseIterable, Identifiable {
    case grid
    case list

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grid: return "Grid"
        case .list: return "List"
        }
    }

    var systemImage: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }

    static func current(_ defaults: UserDefaults = .standard) -> MacProjectLayout {
        defaults.string(forKey: SettingsKeys.projectLayout).flatMap(MacProjectLayout.init(rawValue:)) ?? .grid
    }

    /// Writes the setting; views follow through their `@AppStorage`.
    static func set(_ layout: MacProjectLayout, defaults: UserDefaults = .standard) {
        guard current(defaults) != layout else { return }
        defaults.set(layout.rawValue, forKey: SettingsKeys.projectLayout)
    }
}

// MARK: - Bare photo keys (grid and list)

/// The bare keys that mark photos: 0–5 rating, P pick, X reject, U unflag,
/// 6–9 colour label. P and X toggle (all already flagged → unflag). One table for the grid and the list, the same keys as
/// the loupe and `ShortcutCatalog`.
enum MacPhotoKey: Equatable {
    case rate(Int)
    case flag(Flag)
    case label(ColorLabel)

    /// The action for typed characters, nil for any other key.
    static func action(for characters: String) -> MacPhotoKey? {
        switch characters.lowercased() {
        case "0", "1", "2", "3", "4", "5": return Int(characters).map { .rate($0) }
        case "p": return .flag(.pick)
        case "x": return .flag(.reject)
        case "u": return .flag(.none)
        case "6": return .label(.red)
        case "7": return .label(.yellow)
        case "8": return .label(.green)
        case "9": return .label(.blue)
        default: return nil
        }
    }

    /// Applies the key to `ids`. A label key toggles like the menu: when
    /// every photo already carries that label, it is cleared.
    @MainActor
    func apply(to ids: Set<String>, in library: Library) {
        guard !ids.isEmpty else { return }
        switch self {
        case .rate(let stars):
            library.batchSetRating(stars, ids: ids)
        case .flag(let flag):
            library.batchToggleFlag(flag, ids: ids)
        case .label(let label):
            let allHaveIt = ids.allSatisfy { library.item(id: $0)?.label == label }
            library.batchSetLabel(allHaveIt ? nil : label, ids: ids)
        }
    }
}

// MARK: - Columns

/// The list's columns, left to right.
enum MacListColumn: String, CaseIterable, Identifiable {
    case name, date, size, type, rating, label, flag, number, camera, resolution

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: return "Name"
        case .date: return "Date Created"
        case .size: return "Size"
        case .type: return "Type"
        case .rating: return "Rating"
        case .label: return "Label"
        case .flag: return "Flag"
        case .number: return "No."
        case .camera: return "Camera"
        case .resolution: return "Resolution"
        }
    }

    /// Fixed width; nil = Name, which takes the rest.
    var width: CGFloat? {
        switch self {
        case .name: return nil
        case .date: return 128
        case .size: return 68
        case .type: return 116
        case .rating: return 84
        case .label: return 44
        case .flag: return 40
        case .number: return 40
        case .camera: return 110
        case .resolution: return 88
        }
    }

    /// Name never gets narrower than this (thumbnail plus a readable name).
    static let nameMinWidth: CGFloat = 160
    /// Horizontal padding of a row (both sides together).
    static let rowPadding: CGFloat = 16
    /// Room kept free on the right for a scroll bar that is always shown
    /// (mouse attached), so header and rows share one width either way.
    static let scrollerAllowance: CGFloat = 16

    var isTrailing: Bool { self == .size || self == .number }
    var isCentered: Bool { self == .label || self == .flag }

    /// The Library sort a header click maps to; nil = sorted by the list
    /// itself (the Library has no such sort).
    var librarySortKey: SortKey? {
        switch self {
        case .name: return .filename
        case .date: return .captureTime
        case .type: return .fileType
        case .rating: return .rating
        case .number: return .postingOrder
        case .camera: return .camera
        case .size, .label, .flag, .resolution: return nil
        }
    }

    /// First direction for a local sort (biggest / picks / labelled first
    /// read naturally; sizes and resolutions start with the largest).
    var defaultAscending: Bool {
        switch self {
        case .size, .resolution: return false
        default: return true
        }
    }

    /// Columns dropped first when the list gets narrow, in order.
    private static let dropOrder: [MacListColumn] = [.resolution, .camera, .size, .type, .date, .label, .number, .flag, .rating]

    /// Every column that fits `width` (Name always stays), dropping the
    /// least important first, so a narrow list never clips a column.
    static func visible(forWidth width: CGFloat) -> [MacListColumn] {
        var shown = Set(allCases)
        func needed() -> CGFloat {
            nameMinWidth + rowPadding + shown.compactMap(\.width).reduce(0, +)
        }
        for column in dropOrder where needed() > width {
            shown.remove(column)
        }
        return allCases.filter { shown.contains($0) }
    }
}

/// Columns and their exact widths for a list pane of a given width. Header
/// and rows both lay out from this, so they always line up, and the shown
/// columns always fit: Name takes what is left, never less than its minimum.
struct MacListColumnLayout: Equatable {
    /// Width of the row content (the pane minus the scroll bar room).
    let contentWidth: CGFloat
    let columns: [MacListColumn]
    let nameWidth: CGFloat

    init(paneWidth: CGFloat) {
        let content = max(0, paneWidth - MacListColumn.scrollerAllowance)
        let shown = MacListColumn.visible(forWidth: content)
        let fixed = shown.compactMap(\.width).reduce(0, +)
        contentWidth = content
        columns = shown
        nameWidth = max(0, content - MacListColumn.rowPadding - fixed)
    }

    func width(of column: MacListColumn) -> CGFloat {
        column.width ?? nameWidth
    }
}

/// The list pane / preview split. The preview keeps its width (remembered in
/// `SettingsKeys.listPreviewWidth`) and the list takes the rest.
enum MacListSplit {
    static let minListWidth: CGFloat = 320
    static let minPreviewWidth: CGFloat = 220
    static let defaultPreviewWidth: CGFloat = 360
    static let dividerWidth: CGFloat = 1

    /// The stored preview width clamped so both panes keep their minimum
    /// (the list wins when the window is too small for both).
    static func previewWidth(stored: CGFloat, total: CGFloat) -> CGFloat {
        let available = max(0, total - dividerWidth)
        let maxPreview = max(0, available - minListWidth)
        let wanted = max(minPreviewWidth, stored)
        return min(wanted, maxPreview)
    }
}

/// The list's own sort, for columns the Library cannot sort by.
struct MacListLocalSort: Equatable {
    var column: MacListColumn
    var ascending: Bool
}

/// What a header click does.
enum MacListSortChange: Equatable {
    /// Use this Library sort key (with its default first direction).
    case library(SortKey)
    /// Flip the Library's current direction.
    case toggleLibraryDirection
    /// Sort the list itself.
    case local(MacListLocalSort)

    /// Click on `column` while `local` (if any) or the Library's `sortKey`
    /// is active: the active column flips direction, another column starts
    /// with its default direction.
    static func forClick(on column: MacListColumn, local: MacListLocalSort?, sortKey: SortKey) -> MacListSortChange {
        if let key = column.librarySortKey {
            if local == nil, sortKey == key { return .toggleLibraryDirection }
            return .library(key)
        }
        if let local, local.column == column {
            return .local(MacListLocalSort(column: column, ascending: !local.ascending))
        }
        return .local(MacListLocalSort(column: column, ascending: column.defaultAscending))
    }
}

// MARK: - Local sorting

enum MacListSort {
    /// Sorts by a column the Library can't sort by. Missing values (no label,
    /// resolution not loaded yet) sort last in both directions; ties fall
    /// back to the filename, so the order is always stable.
    static func sorted(_ items: [CardItem], by column: MacListColumn, ascending: Bool,
                       pixelSizes: [String: CGSize] = [:]) -> [CardItem] {
        items.sorted { a, b in
            let byName = a.baseName.localizedStandardCompare(b.baseName) == .orderedAscending
            func order<T: Comparable>(_ x: T?, _ y: T?) -> Bool {
                switch (x, y) {
                case (nil, nil): return byName
                case (nil, _?): return false
                case (_?, nil): return true
                case let (x?, y?):
                    if x == y { return byName }
                    return ascending ? x < y : x > y
                }
            }
            switch column {
            case .size:
                return order(a.totalSize > 0 ? a.totalSize : nil, b.totalSize > 0 ? b.totalSize : nil)
            case .label:
                return order(a.label.map(labelRank), b.label.map(labelRank))
            case .flag:
                return order(flagRank(a.flag), flagRank(b.flag))
            case .resolution:
                return order(pixelSizes[a.id].map { $0.width * $0.height },
                             pixelSizes[b.id].map { $0.width * $0.height })
            default:
                return byName
            }
        }
    }

    /// Label order as in Lightroom / Bridge: Red, Yellow, Green, Blue, Purple.
    static func labelRank(_ label: ColorLabel) -> Int {
        ColorLabel.allCases.firstIndex(of: label) ?? 0
    }

    /// Picks first, then unflagged, then rejects.
    static func flagRank(_ flag: Flag) -> Int {
        switch flag {
        case .pick: return 0
        case .none: return 1
        case .reject: return 2
        }
    }
}

// MARK: - Cell text

enum MacListFormat {
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "dd.MM.yy, HH:mm:ss"
        return f
    }()

    /// "24.11.26, 14:03:07", numeric like Bridge, never a month name.
    static func date(_ date: Date) -> String { dateFormatter.string(from: date) }

    /// "24.6 MB" (decimal megabytes like Finder); unknown size is "–".
    static func size(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "–" }
        let mb = Double(bytes) / 1_000_000
        return String(format: "%.1f MB", mb)
    }

    /// "6000×4000", "–" while unknown.
    static func resolution(_ size: CGSize?) -> String {
        guard let size, size.width > 0, size.height > 0 else { return "–" }
        return LoupeFormat.resolution(size)
    }

    /// File name as Finder shows it: the RAW for a pair, else the image or
    /// video. Photos-library assets use their original name once known.
    static func fileName(for item: CardItem, originalFilename: String? = nil) -> String {
        if let url = item.rawURL ?? item.jpegURL ?? item.videoURL { return url.lastPathComponent }
        return originalFilename ?? item.baseName
    }

    /// Bridge-style type: "Camera Raw image", "JPEG image", "HEIC image",
    /// "RAW+JPEG", "Video".
    static func typeLabel(for item: CardItem, originalFilename: String? = nil) -> String {
        if item.kind == .video { return "Video" }
        if item.assetLocalID != nil {
            if item.assetIsRaw == true { return "Camera Raw image" }
            if let ext = originalFilename.map({ ($0 as NSString).pathExtension }), !ext.isEmpty {
                return imageType(ext: ext)
            }
            return "Image"
        }
        switch item.kind {
        case .rawPlusJpeg:
            let ext = item.jpegURL?.pathExtension.lowercased() ?? ""
            return FileTypes.jpeg.contains(ext) ? "RAW+JPEG" : "RAW+\(ext.uppercased())"
        case .rawOnly:
            return "Camera Raw image"
        case .jpegOnly:
            return imageType(ext: item.jpegURL?.pathExtension ?? "jpg")
        case .video:
            return "Video"
        }
    }

    /// Type name for one file extension.
    static func imageType(ext: String) -> String {
        let ext = ext.lowercased()
        if FileTypes.raw.contains(ext) { return "Camera Raw image" }
        if FileTypes.video.contains(ext) { return "Video" }
        switch ext {
        case "jpg", "jpeg", "jfif": return "JPEG image"
        case "heic", "heif": return "HEIC image"
        case "tif", "tiff": return "TIFF image"
        default: return "\(ext.uppercased()) image"
        }
    }
}

// MARK: - Lazily loaded row metadata

/// Camera, resolution and (for Photos-library assets) the original file
/// name, read per row as it scrolls into view, never for the whole project
/// up front. Lives as long as the list.
@MainActor
@Observable
final class MacListMetaCache {
    struct Entry: Equatable {
        var camera: String?
        var pixelSize: CGSize?
        var originalFilename: String?
    }

    private(set) var entries: [String: Entry] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []

    /// Pixel sizes known so far (for the Resolution sort).
    var pixelSizes: [String: CGSize] { entries.compactMapValues(\.pixelSize) }

    func load(_ item: CardItem) async {
        guard entries[item.id] == nil, !inFlight.contains(item.id) else { return }
        inFlight.insert(item.id)
        defer { inFlight.remove(item.id) }
        var entry = Entry(camera: item.camera)
        if let assetID = item.assetLocalID {
            if let info = await PhotoLibrarySource.shared.basicInfo(assetID: assetID) {
                entry.pixelSize = info.pixelSize
            }
            entry.originalFilename = await PhotoLibrarySource.shared.originalFilename(assetID: assetID)
        } else if let url = item.videoURL ?? item.previewURL {
            let meta = await ThumbnailStore.metadata(for: url)
            entry.pixelSize = meta.pixelSize
            if entry.camera == nil { entry.camera = meta.cameraModel }
        }
        guard !Task.isCancelled else { return }
        entries[item.id] = entry
    }
}
