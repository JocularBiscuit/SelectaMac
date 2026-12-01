import XCTest
@testable import SelectaMac

/// The RAW+JPEG pair rule for ⌘C / drag-out and the pasteboard URL plan.
final class CopyOutTests: XCTestCase {

    private func item(_ name: String, raw: Bool = false, jpeg: Bool = false, video: Bool = false,
                      asset: String? = nil) -> CardItem {
        let dir = URL(fileURLWithPath: "/Volumes/CARD/DCIM")
        var item = CardItem(id: "card|\(name.lowercased())", baseName: name, fileDate: Date())
        if raw { item.rawURL = dir.appendingPathComponent("\(name).ARW") }
        if jpeg { item.jpegURL = dir.appendingPathComponent("\(name).JPG") }
        if video { item.videoURL = dir.appendingPathComponent("\(name).MP4") }
        item.assetLocalID = asset
        return item
    }

    func testPairFollowsSetting() {
        XCTAssertEqual(PairCopyChoice.rawOnly.select(raw: "r", photo: "j", video: nil), ["r"])
        XCTAssertEqual(PairCopyChoice.jpegOnly.select(raw: "r", photo: "j", video: nil), ["j"])
        XCTAssertEqual(PairCopyChoice.both.select(raw: "r", photo: "j", video: nil), ["r", "j"])
    }

    func testSingleFilesIgnoreSetting() {
        for choice in PairCopyChoice.allCases {
            XCTAssertEqual(choice.select(raw: "r", photo: nil, video: nil), ["r"])
            XCTAssertEqual(choice.select(raw: nil, photo: "j", video: nil), ["j"])
            XCTAssertEqual(choice.select(raw: nil, photo: nil, video: "v"), ["v"])
            XCTAssertEqual(choice.select(raw: String?.none, photo: nil, video: nil), [])
        }
    }

    func testDefaultIsRawOnlyAndStoredValueIsRead() {
        let defaults = TestDefaults.make()
        XCTAssertEqual(PairCopyChoice.stored(in: defaults), .rawOnly)
        defaults.set("both", forKey: PairCopyChoice.defaultsKey)
        XCTAssertEqual(PairCopyChoice.stored(in: defaults), .both)
        defaults.set("nonsense", forKey: PairCopyChoice.defaultsKey)
        XCTAssertEqual(PairCopyChoice.stored(in: defaults), .rawOnly)
    }

    func testFileURLsForFolderItems() {
        let pair = item("A", raw: true, jpeg: true)
        XCTAssertEqual(CopyOutPlan.fileURLs(for: pair, choice: .rawOnly).map(\.lastPathComponent), ["A.ARW"])
        XCTAssertEqual(CopyOutPlan.fileURLs(for: pair, choice: .jpegOnly).map(\.lastPathComponent), ["A.JPG"])
        XCTAssertEqual(CopyOutPlan.fileURLs(for: pair, choice: .both).map(\.lastPathComponent), ["A.ARW", "A.JPG"])
        XCTAssertEqual(CopyOutPlan.fileURLs(for: item("V", video: true), choice: .rawOnly).map(\.lastPathComponent), ["V.MP4"])
    }

    func testPasteboardURLsKeepOrderSkipLibraryItemsAndDuplicates() {
        let a = item("A", raw: true, jpeg: true)
        let b = item("B", jpeg: true)
        let lib = item("L", asset: "ASSET-1")
        let plan = CopyOutPlan.pasteboardURLs(for: [a, lib, b, a], choice: .rawOnly)
        XCTAssertEqual(plan.urls.map(\.lastPathComponent), ["A.ARW", "B.JPG"])
        XCTAssertEqual(plan.libraryItems.map(\.id), [lib.id])
        XCTAssertTrue(CopyOutPlan.pasteboardURLs(for: [], choice: .both).urls.isEmpty)
    }

    func testMessageAndStaleFolders() {
        XCTAssertEqual(CopyOutPlan.preparingMessage(count: 1), "Preparing 1 photo…")
        XCTAssertEqual(CopyOutPlan.preparingMessage(count: 12), "Preparing 12 photos…")
        let now = Date()
        let fresh = (url: URL(fileURLWithPath: "/c/fresh"), modified: now.addingTimeInterval(-60))
        let old = (url: URL(fileURLWithPath: "/c/old"), modified: now.addingTimeInterval(-3 * 86400))
        XCTAssertEqual(CopyOutPlan.staleFolders([fresh, old], now: now).map(\.lastPathComponent), ["old"])
    }

    func testDragOutShortcutIsListed() {
        XCTAssertEqual(ShortcutCatalog.dragOut.keys, "⌥ + drag")
        XCTAssertTrue(ShortcutCatalog.entries(.grid).contains { $0.id == ShortcutCatalog.dragOut.id })
        XCTAssertTrue(ShortcutCatalog.entries(.list).contains { $0.id == ShortcutCatalog.dragOut.id })
    }
}
