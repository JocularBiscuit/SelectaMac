import XCTest
@testable import SelectaMac

final class PreviewCacheTests: XCTestCase {
    func testFileNameRoundTrip() {
        let name = PreviewCacheKey.fileName(itemID: "photoslib|abc", stamp: "a|100", pixels: 2560)
        let p = PreviewCacheKey.parse(name)
        XCTAssertEqual(p?.pixels, 2560)
        XCTAssertEqual(p?.idHash, PreviewCacheKey.hash("photoslib|abc"))
    }

    func testStaleWhenStampChanges() {
        let name = PreviewCacheKey.fileName(itemID: "x|a", stamp: PreviewCacheKey.fileStamp(modified: Date(timeIntervalSince1970: 10), size: 5), pixels: 2560)
        XCTAssertTrue(PreviewCacheKey.isFresh(fileName: name, itemID: "x|a",
                      stamp: PreviewCacheKey.fileStamp(modified: Date(timeIntervalSince1970: 10), size: 5), minPixels: 2560))
        // edited file: mtime changed
        XCTAssertFalse(PreviewCacheKey.isFresh(fileName: name, itemID: "x|a",
                      stamp: PreviewCacheKey.fileStamp(modified: Date(timeIntervalSince1970: 11), size: 5), minPixels: 2560))
        // size changed
        XCTAssertFalse(PreviewCacheKey.isFresh(fileName: name, itemID: "x|a",
                      stamp: PreviewCacheKey.fileStamp(modified: Date(timeIntervalSince1970: 10), size: 6), minPixels: 2560))
        // other item
        XCTAssertFalse(PreviewCacheKey.isFresh(fileName: name, itemID: "x|b",
                      stamp: PreviewCacheKey.fileStamp(modified: Date(timeIntervalSince1970: 10), size: 5), minPixels: 2560))
    }

    func testTooSmallPreviewIsNotFresh() {
        let name = PreviewCacheKey.fileName(itemID: "i", stamp: "s", pixels: 1024)
        XCTAssertFalse(PreviewCacheKey.isFresh(fileName: name, itemID: "i", stamp: "s", minPixels: 2560))
        XCTAssertTrue(PreviewCacheKey.isFresh(fileName: name, itemID: "i", stamp: "s", minPixels: 1024))
    }

    func testAssetStampChangesWithModificationDate() {
        XCTAssertNotEqual(PreviewCacheKey.assetStamp(modified: Date(timeIntervalSince1970: 1)),
                          PreviewCacheKey.assetStamp(modified: Date(timeIntervalSince1970: 2)))
    }

    func testEvictionDropsOldestFirstUntilUnderCap() {
        let now = Date()
        let entries = [
            PreviewEviction.Entry(name: "new", size: 400, lastAccess: now),
            PreviewEviction.Entry(name: "old", size: 400, lastAccess: now.addingTimeInterval(-100)),
            PreviewEviction.Entry(name: "mid", size: 400, lastAccess: now.addingTimeInterval(-50)),
        ]
        XCTAssertEqual(PreviewEviction.plan(entries: entries, capBytes: 1200), [])
        XCTAssertEqual(PreviewEviction.plan(entries: entries, capBytes: 900), ["old"])
        XCTAssertEqual(PreviewEviction.plan(entries: entries, capBytes: 500), ["old", "mid"])
        XCTAssertEqual(PreviewEviction.plan(entries: entries, capBytes: 0), ["old", "mid", "new"])
    }

    func testOrderingStartsAtFocusAndFansOut() {
        XCTAssertEqual(PreviewOrdering.prioritized(count: 5, focus: 2), [2, 3, 1, 4, 0])
        XCTAssertEqual(PreviewOrdering.prioritized(count: 3, focus: nil), [0, 1, 2])
        XCTAssertEqual(PreviewOrdering.prioritized(count: 0, focus: 1), [])
    }

    func testQueuePopsByPriorityThenFIFOAndDedupes() {
        var q = PreviewJobQueue<Int>()
        q.enqueue(id: "c", priority: 2, payload: 3)
        q.enqueue(id: "a", priority: 0, payload: 1)
        q.enqueue(id: "b", priority: 0, payload: 2)
        q.enqueue(id: "a", priority: 0, payload: 99)   // duplicate ignored
        XCTAssertEqual(q.count, 3)
        XCTAssertEqual(q.pop()?.id, "a")
        XCTAssertEqual(q.pop()?.id, "b")
        XCTAssertEqual(q.pop()?.id, "c")
        XCTAssertNil(q.pop())
    }
}
