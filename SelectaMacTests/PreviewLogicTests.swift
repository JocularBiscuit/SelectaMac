import XCTest
@testable import SelectaMac

/// Where the preview starts, how a photo moves inside it, panel sizing.
final class PreviewLogicTests: XCTestCase {
    private let ids = ["a", "b", "c", "d"]

    func testStartsAtLastClickedNumberedPhoto() {
        XCTAssertEqual(MacPreviewLogic.startID(orderedSelection: ["x", "c"], numberedIDs: ids), "c")
        // Unnumbered ones are skipped.
        XCTAssertEqual(MacPreviewLogic.startID(orderedSelection: ["b", "x"], numberedIDs: ids), "b")
    }

    func testUnnumberedOrNoSelectionStartsAtOne() {
        XCTAssertNil(MacPreviewLogic.startID(orderedSelection: ["x"], numberedIDs: ids))
        XCTAssertNil(MacPreviewLogic.startID(orderedSelection: [], numberedIDs: ids))
        XCTAssertEqual(MacPreviewLogic.startIndex(ids: ids, currentID: nil), 0)
        XCTAssertEqual(MacPreviewLogic.startIndex(ids: ids, currentID: "zzz"), 0)
        XCTAssertEqual(MacPreviewLogic.startIndex(ids: ids, currentID: "c"), 2)
    }

    func testMoveEarlierAndLater() {
        XCTAssertEqual(MacPreviewLogic.moved(ids, id: "c", by: -1), ["a", "c", "b", "d"])
        XCTAssertEqual(MacPreviewLogic.moved(ids, id: "b", by: 1), ["a", "c", "b", "d"])
    }

    func testMoveStopsAtTheEnds() {
        XCTAssertNil(MacPreviewLogic.moved(ids, id: "a", by: -1))
        XCTAssertNil(MacPreviewLogic.moved(ids, id: "d", by: 1))
        XCTAssertNil(MacPreviewLogic.moved(ids, id: "nope", by: 1))
    }

    func testDropTakesThePlaceOfTheTargetTile() {
        XCTAssertEqual(MacPreviewLogic.moved(ids, id: "a", to: 2), ["b", "c", "a", "d"])
        XCTAssertEqual(MacPreviewLogic.moved(ids, id: "d", to: 0), ["d", "a", "b", "c"])
        XCTAssertNil(MacPreviewLogic.moved(ids, id: "b", to: 1))
    }

    func testPrefetchesNeighboursInRange() {
        XCTAssertEqual(MacPreviewLogic.prefetchIndices(current: 0, count: 5), [1, 2])
        XCTAssertEqual(MacPreviewLogic.prefetchIndices(current: 2, count: 4), [1, 3])
        XCTAssertEqual(MacPreviewLogic.prefetchIndices(current: 0, count: 1), [])
    }

    func testPanelHidesOnNarrowWindows() {
        XCTAssertTrue(MacPreviewLogic.panelFits(totalWidth: 1000, panelWidth: 300))
        XCTAssertFalse(MacPreviewLogic.panelFits(totalWidth: 760, panelWidth: 300))
        XCTAssertEqual(MacPreviewLogic.clampedPanelWidth(900, totalWidth: 1000), 480)
        XCTAssertEqual(MacPreviewLogic.clampedPanelWidth(100, totalWidth: 1400), 220)
    }
}
