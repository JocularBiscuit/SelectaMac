import XCTest
import SwiftData
@testable import SelectaMac

/// The Bridge-style list view's pure logic: type labels, cell text, header
/// sort clicks, local sorting, narrow-width columns, bare photo keys and
/// the remembered Grid / List choice.
@MainActor
final class ListViewTests: XCTestCase {

    private func item(_ name: String, raw: String? = nil, image: String? = nil, video: String? = nil,
                      rawSize: Int64 = 0, jpegSize: Int64 = 0) -> CardItem {
        CardItem(
            id: "test-card|\(name.lowercased())",
            baseName: name,
            rawURL: raw.map { URL(fileURLWithPath: "/card/\(name).\($0)") },
            jpegURL: image.map { URL(fileURLWithPath: "/card/\(name).\($0)") },
            videoURL: video.map { URL(fileURLWithPath: "/card/\(name).\($0)") },
            rawSize: rawSize,
            jpegSize: jpegSize,
            fileDate: Date(timeIntervalSince1970: 0)
        )
    }

    // MARK: Type labels

    func testTypeLabelsForFiles() {
        XCTAssertEqual(MacListFormat.typeLabel(for: item("A", raw: "ARW")), "Camera Raw image")
        XCTAssertEqual(MacListFormat.typeLabel(for: item("A", image: "JPG")), "JPEG image")
        XCTAssertEqual(MacListFormat.typeLabel(for: item("A", image: "heic")), "HEIC image")
        XCTAssertEqual(MacListFormat.typeLabel(for: item("A", image: "png")), "PNG image")
        XCTAssertEqual(MacListFormat.typeLabel(for: item("A", image: "tif")), "TIFF image")
        XCTAssertEqual(MacListFormat.typeLabel(for: item("A", raw: "NEF", image: "JPG")), "RAW+JPEG")
        XCTAssertEqual(MacListFormat.typeLabel(for: item("A", raw: "ARW", image: "HEIF")), "RAW+HEIF")
        XCTAssertEqual(MacListFormat.typeLabel(for: item("A", video: "MOV")), "Video")
    }

    func testTypeLabelsForPhotosLibraryAssets() {
        var asset = CardItem(id: "photoslib|x", baseName: "ABCD1234", fileDate: Date())
        asset.assetLocalID = "X"
        asset.assetKind = .jpegOnly
        XCTAssertEqual(MacListFormat.typeLabel(for: asset), "Image")
        XCTAssertEqual(MacListFormat.typeLabel(for: asset, originalFilename: "IMG_0001.HEIC"), "HEIC image")
        XCTAssertEqual(MacListFormat.typeLabel(for: asset, originalFilename: "IMG_0001.JPG"), "JPEG image")
        asset.assetIsRaw = true
        XCTAssertEqual(MacListFormat.typeLabel(for: asset, originalFilename: "IMG_0001.DNG"), "Camera Raw image")
        asset.assetKind = .video
        XCTAssertEqual(MacListFormat.typeLabel(for: asset), "Video")
    }

    // MARK: Cell text

    func testFileNameDateSizeAndResolution() {
        XCTAssertEqual(MacListFormat.fileName(for: item("DSC01", raw: "ARW", image: "JPG")), "DSC01.ARW")
        XCTAssertEqual(MacListFormat.fileName(for: item("DSC02", image: "JPG")), "DSC02.JPG")
        var asset = CardItem(id: "photoslib|x", baseName: "ABCD1234", fileDate: Date())
        asset.assetLocalID = "X"
        XCTAssertEqual(MacListFormat.fileName(for: asset), "ABCD1234")
        XCTAssertEqual(MacListFormat.fileName(for: asset, originalFilename: "IMG_7.HEIC"), "IMG_7.HEIC")

        var components = DateComponents()
        (components.year, components.month, components.day) = (2026, 11, 4)
        (components.hour, components.minute, components.second) = (9, 5, 7)
        let date = Calendar.current.date(from: components)!
        XCTAssertEqual(MacListFormat.date(date), "04.11.26, 09:05:07")

        XCTAssertEqual(MacListFormat.size(0), "–")
        XCTAssertEqual(MacListFormat.size(24_600_000), "24.6 MB")
        XCTAssertEqual(MacListFormat.size(870_000), "0.9 MB")

        XCTAssertEqual(MacListFormat.resolution(nil), "–")
        XCTAssertEqual(MacListFormat.resolution(CGSize(width: 6000, height: 4000)), "6000×4000")
    }

    // MARK: Header clicks

    func testHeaderClicksMapToLibrarySortOrLocalSort() {
        XCTAssertEqual(MacListSortChange.forClick(on: .name, local: nil, sortKey: .captureTime), .library(.filename))
        XCTAssertEqual(MacListSortChange.forClick(on: .date, local: nil, sortKey: .captureTime), .toggleLibraryDirection)
        XCTAssertEqual(MacListSortChange.forClick(on: .number, local: nil, sortKey: .captureTime), .library(.postingOrder))
        XCTAssertEqual(MacListSortChange.forClick(on: .camera, local: nil, sortKey: .rating), .library(.camera))
        XCTAssertEqual(MacListSortChange.forClick(on: .type, local: nil, sortKey: .rating), .library(.fileType))
        XCTAssertEqual(MacListSortChange.forClick(on: .rating, local: nil, sortKey: .rating), .toggleLibraryDirection)

        // Local columns: first click uses the default direction, second flips.
        let size = MacListSortChange.forClick(on: .size, local: nil, sortKey: .captureTime)
        XCTAssertEqual(size, .local(MacListLocalSort(column: .size, ascending: false)))
        XCTAssertEqual(MacListSortChange.forClick(on: .size, local: MacListLocalSort(column: .size, ascending: false), sortKey: .captureTime),
                       .local(MacListLocalSort(column: .size, ascending: true)))
        XCTAssertEqual(MacListSortChange.forClick(on: .label, local: MacListLocalSort(column: .size, ascending: true), sortKey: .captureTime),
                       .local(MacListLocalSort(column: .label, ascending: true)))

        // Back from a local sort to the Library's key: switch, don't flip.
        XCTAssertEqual(MacListSortChange.forClick(on: .date, local: MacListLocalSort(column: .size, ascending: true), sortKey: .captureTime),
                       .library(.captureTime))
    }

    // MARK: Local sorting

    func testLocalSortBySizeKeepsUnknownLast() {
        let small = item("B", image: "jpg", jpegSize: 1_000)
        let big = item("A", raw: "arw", image: "jpg", rawSize: 20_000, jpegSize: 5_000)
        let unknown = item("C", image: "jpg")
        let descending = MacListSort.sorted([small, unknown, big], by: .size, ascending: false).map(\.baseName)
        XCTAssertEqual(descending, ["A", "B", "C"])
        let ascending = MacListSort.sorted([small, unknown, big], by: .size, ascending: true).map(\.baseName)
        XCTAssertEqual(ascending, ["B", "A", "C"])
    }

    func testLocalSortByLabelFlagAndResolution() {
        var red = item("R", image: "jpg"); red.label = .red
        var blue = item("B", image: "jpg"); blue.label = .blue
        var none = item("N", image: "jpg")
        XCTAssertEqual(MacListSort.sorted([none, blue, red], by: .label, ascending: true).map(\.baseName), ["R", "B", "N"])
        XCTAssertEqual(MacListSort.sorted([none, blue, red], by: .label, ascending: false).map(\.baseName), ["B", "R", "N"])

        red.flag = .reject
        blue.flag = .pick
        none.flag = .none
        XCTAssertEqual(MacListSort.sorted([red, none, blue], by: .flag, ascending: true).map(\.baseName), ["B", "N", "R"])

        let sizes = [red.id: CGSize(width: 100, height: 100), blue.id: CGSize(width: 6000, height: 4000)]
        XCTAssertEqual(MacListSort.sorted([red, none, blue], by: .resolution, ascending: false, pixelSizes: sizes).map(\.baseName),
                       ["B", "R", "N"])
        // Ties fall back to the filename.
        let a = item("IMG_10", image: "jpg"), b = item("IMG_9", image: "jpg")
        XCTAssertEqual(MacListSort.sorted([a, b], by: .flag, ascending: true).map(\.baseName), ["IMG_9", "IMG_10"])
    }

    // MARK: Columns

    func testColumnsDropLeastImportantFirstWhenNarrow() {
        XCTAssertEqual(MacListColumn.visible(forWidth: 5_000), MacListColumn.allCases)
        let narrow = MacListColumn.visible(forWidth: 600)
        XCTAssertTrue(narrow.contains(.name))
        XCTAssertTrue(narrow.contains(.rating))
        XCTAssertFalse(narrow.contains(.resolution))
        XCTAssertFalse(narrow.contains(.camera))
        XCTAssertEqual(MacListColumn.visible(forWidth: 10), [.name])
        // Whatever is shown fits.
        for width in stride(from: 200, through: 1400, by: 50) {
            let shown = MacListColumn.visible(forWidth: CGFloat(width))
            let needed = MacListColumn.nameMinWidth + MacListColumn.rowPadding + shown.compactMap(\.width).reduce(0, +)
            XCTAssertTrue(needed <= CGFloat(width) || shown == [.name], "width \(width)")
        }
    }

    func testColumnsDropInTheAgreedOrder() {
        let all = MacListColumn.allCases
        let full = MacListColumn.nameMinWidth + MacListColumn.rowPadding + all.compactMap(\.width).reduce(0, +)
        let order: [MacListColumn] = [.resolution, .camera, .size, .type, .date, .label, .number, .flag, .rating]
        // Just short of each step drops exactly the next column in order.
        var remaining = full
        var dropped: [MacListColumn] = []
        for column in order {
            let shown = MacListColumn.visible(forWidth: remaining - 1)
            dropped.append(column)
            XCTAssertEqual(shown, all.filter { !dropped.contains($0) }, "dropping \(column)")
            remaining -= column.width ?? 0
        }
        XCTAssertEqual(MacListColumn.visible(forWidth: full), all)
    }

    func testLayoutFillsThePaneExactlyAndNeverOverflows() {
        for pane in stride(from: 320, through: 1600, by: 7) {
            let layout = MacListColumnLayout(paneWidth: CGFloat(pane))
            XCTAssertEqual(layout.contentWidth, CGFloat(pane) - MacListColumn.scrollerAllowance)
            XCTAssertGreaterThanOrEqual(layout.nameWidth, MacListColumn.nameMinWidth, "pane \(pane)")
            let total = MacListColumn.rowPadding + layout.columns.map(layout.width(of:)).reduce(0, +)
            XCTAssertEqual(total, layout.contentWidth, accuracy: 0.001, "pane \(pane)")
            XCTAssertEqual(layout.columns.first, .name)
        }
        // A typical list pane next to the preview keeps the important columns.
        let typical = MacListColumnLayout(paneWidth: 800)
        XCTAssertTrue([.rating, .label, .flag, .number, .date].allSatisfy(typical.columns.contains))
    }

    func testPreviewWidthIsClampedSoBothPanesFit() {
        XCTAssertEqual(MacListSplit.previewWidth(stored: 360, total: 1200), 360)
        XCTAssertEqual(MacListSplit.previewWidth(stored: 50, total: 1200), MacListSplit.minPreviewWidth)
        // Too wide a stored preview leaves the list its minimum.
        XCTAssertEqual(MacListSplit.previewWidth(stored: 2000, total: 1000),
                       1000 - MacListSplit.dividerWidth - MacListSplit.minListWidth)
        // Window too small for both: the list wins.
        XCTAssertEqual(MacListSplit.previewWidth(stored: 360, total: 300), 0)
    }

    // MARK: Keys

    func testPhotoKeys() {
        XCTAssertEqual(MacPhotoKey.action(for: "0"), .rate(0))
        XCTAssertEqual(MacPhotoKey.action(for: "5"), .rate(5))
        XCTAssertEqual(MacPhotoKey.action(for: "P"), .flag(.pick))
        XCTAssertEqual(MacPhotoKey.action(for: "x"), .flag(.reject))
        XCTAssertEqual(MacPhotoKey.action(for: "u"), .flag(.none))
        XCTAssertEqual(MacPhotoKey.action(for: "6"), .label(.red))
        XCTAssertEqual(MacPhotoKey.action(for: "7"), .label(.yellow))
        XCTAssertEqual(MacPhotoKey.action(for: "8"), .label(.green))
        XCTAssertEqual(MacPhotoKey.action(for: "9"), .label(.blue))
        XCTAssertNil(MacPhotoKey.action(for: "g"))
        XCTAssertNil(MacPhotoKey.action(for: "l"))
        XCTAssertNil(MacPhotoKey.action(for: "i"))
        // The view keys G / L must not collide with any photo key.
        for key in ["g", "l"] { XCTAssertNil(MacPhotoKey.action(for: key)) }
    }

    func testLabelKeyTogglesLikeTheMenu() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: AssetRecord.self, CardSession.self, ProjectRecord.self, configurations: config)
        let library = Library(context: ModelContext(container), defaults: TestDefaults.make())

        let a = item("A", image: "jpg"), b = item("B", image: "jpg")
        library._setItemsForTesting([a, b])
        let ids: Set<String> = [a.id, b.id]
        MacPhotoKey.label(.red).apply(to: ids, in: library)
        XCTAssertEqual(library.item(id: a.id)?.label, .red)
        XCTAssertEqual(library.item(id: b.id)?.label, .red)
        MacPhotoKey.label(.red).apply(to: ids, in: library)
        XCTAssertNil(library.item(id: a.id)?.label)
        MacPhotoKey.rate(4).apply(to: [a.id], in: library)
        XCTAssertEqual(library.item(id: a.id)?.rating, 4)
        MacPhotoKey.flag(.pick).apply(to: ids, in: library)
        XCTAssertEqual(library.item(id: b.id)?.flag, .pick)
    }

    // MARK: Layout setting

    func testLayoutIsRememberedAndListEndsNumbering() throws {
        let suite = "ListViewTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(MacProjectLayout.current(defaults), .grid)
        MacProjectLayout.set(.list, defaults: defaults)
        XCTAssertEqual(MacProjectLayout.current(defaults), .list)
        defaults.set("bogus", forKey: SettingsKeys.projectLayout)
        XCTAssertEqual(MacProjectLayout.current(defaults), .grid)
    }

    func testNumberingSwitchesBackToGrid() throws {
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: SettingsKeys.projectLayout)
        defer {
            if let previous { defaults.set(previous, forKey: SettingsKeys.projectLayout) }
            else { defaults.removeObject(forKey: SettingsKeys.projectLayout) }
        }
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: AssetRecord.self, CardSession.self, ProjectRecord.self, configurations: config)
        let library = Library(context: ModelContext(container), defaults: TestDefaults.make())
        let project = ProjectRecord(name: "P")
        library._setOpenedProjectForTesting(project)
        let actions = MacProjectActions(library: library)

        actions.setLayout(.list)
        XCTAssertEqual(MacProjectLayout.current(), .list)
        actions.setNumbering(true)
        XCTAssertTrue(actions.isNumbering)
        XCTAssertEqual(MacProjectLayout.current(), .grid, "numbering lives in the grid")
        actions.setLayout(.list)
        XCTAssertFalse(actions.isNumbering, "the list has no numbering mode")
    }

    func testCatalogListsGridListShortcuts() {
        XCTAssertEqual(ShortcutCatalog.asGrid.keys, "⌥⌘1")
        XCTAssertEqual(ShortcutCatalog.asList.keys, "⌥⌘2")
        XCTAssertEqual(ShortcutCatalog.gridListKeys.menuTitle, "Grid / List (G / L)")
        XCTAssertTrue(ShortcutCatalog.entries(.list).contains { $0.id == ShortcutCatalog.asList.id })
    }
}
