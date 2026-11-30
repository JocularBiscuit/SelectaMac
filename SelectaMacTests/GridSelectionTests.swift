import XCTest
@testable import SelectaMac

/// ⇧-click range maths and the grid geometry drag-select relies on.
final class GridSelectionTests: XCTestCase {

    private let order = ["a", "b", "c", "d", "e", "f", "g"]

    // MARK: MacRangeSelection

    func testRangeForwardIsInclusive() {
        XCTAssertEqual(MacRangeSelection.ids(from: "b", to: "e", in: order), ["b", "c", "d", "e"])
    }

    func testRangeBackwardIsInclusive() {
        XCTAssertEqual(MacRangeSelection.ids(from: "f", to: "c", in: order), ["c", "d", "e", "f"])
    }

    func testRangeOnAnchorItselfIsOnePhoto() {
        XCTAssertEqual(MacRangeSelection.ids(from: "d", to: "d", in: order), ["d"])
    }

    func testRangeWithoutAnchorIsJustTarget() {
        XCTAssertEqual(MacRangeSelection.ids(from: nil, to: "c", in: order), ["c"])
        XCTAssertEqual(MacRangeSelection.ids(from: "gone", to: "c", in: order), ["c"])
    }

    func testRangeWithMissingTargetIsEmpty() {
        XCTAssertEqual(MacRangeSelection.ids(from: "a", to: "gone", in: order), [])
    }

    /// The live bug: drag-select the first row (a…e), then ⇧-click the last
    /// photo. The drag's end (e) is the anchor, so f and g are both added.
    func testShiftClickAfterDragAddsEverythingToTheEnd() {
        var selection: Set<String> = ["a", "b", "c", "d", "e"]
        selection.formUnion(MacRangeSelection.ids(from: "e", to: "g", in: order))
        XCTAssertEqual(selection, Set(order))
    }

    // MARK: MacGridMetrics

    /// 3 columns of 100 pt: inner width = 3·100 + 2·spacing.
    private var metrics: MacGridMetrics {
        let s = MacGridMetrics.spacing, p = MacGridMetrics.padding
        return MacGridMetrics(width: 300 + 2 * s + 2 * p, size: 100)
    }

    func testCellsAreSquaresOfTheColumnWidth() {
        XCTAssertEqual(metrics.columns, 3)
        XCTAssertEqual(metrics.cellSize, 100, accuracy: 0.001)
    }

    func testHitTestingFollowsSquareRows() {
        let p = MacGridMetrics.padding, pitch = metrics.cellSize + MacGridMetrics.spacing
        // Centre of each cell maps to its own index (row-major).
        for index in 0..<7 {
            let point = CGPoint(x: p + CGFloat(index % 3) * pitch + 50,
                                y: p + CGFloat(index / 3) * pitch + 50)
            XCTAssertEqual(metrics.index(at: point, count: 7), index)
        }
        // Bottom edge of row 0 is still row 0; one pitch down is row 1.
        XCTAssertEqual(metrics.index(at: CGPoint(x: p + 10, y: p + 99), count: 7), 0)
        XCTAssertEqual(metrics.index(at: CGPoint(x: p + 10, y: p + pitch + 1), count: 7), 3)
        // Past the last photo clamps to it.
        XCTAssertEqual(metrics.index(at: CGPoint(x: p + 2 * pitch + 50, y: p + 2 * pitch + 50), count: 7), 6)
    }

    func testDragSelectionRunIsInclusive() {
        let items = order.map {
            CardItem(id: $0, baseName: $0, rawURL: nil, jpegURL: nil, videoURL: nil,
                     rawSize: 0, jpegSize: 0, fileDate: Date(timeIntervalSince1970: 0),
                     rating: 0, flag: .none, label: nil)
        }
        let drag = MacDragSelection(start: 1, base: [], adding: true)
        XCTAssertEqual(drag.selection(to: 3, in: items), ["b", "c", "d"])
    }

    // MARK: MacGridClick (mouse-down acts at once)

    func testPlainClickSelectsOnlyThatPhotoAtOnce() {
        let press = MacGridClick.press(at: 2, in: order, selection: ["a", "b"], anchorID: "a",
                                       shift: false, command: false, clickCount: 1)
        XCTAssertEqual(press.selection, ["c"])
        XCTAssertFalse(press.opensLoupe)
        XCTAssertEqual(press.drag, MacDragSelection(start: 2, base: [], adding: true))
    }

    func testPlainDoubleClickOpensLoupe() {
        let press = MacGridClick.press(at: 4, in: order, selection: ["e"], anchorID: "e",
                                       shift: false, command: false, clickCount: 2)
        XCTAssertEqual(press.selection, ["e"])
        XCTAssertTrue(press.opensLoupe)
    }

    func testCommandClickTogglesAndDragFollowsFirstPhotoState() {
        let add = MacGridClick.press(at: 3, in: order, selection: ["a"], anchorID: "a",
                                     shift: false, command: true, clickCount: 1)
        XCTAssertEqual(add.selection, ["a", "d"])
        XCTAssertEqual(add.drag, MacDragSelection(start: 3, base: ["a"], adding: true))

        let remove = MacGridClick.press(at: 0, in: order, selection: ["a", "d"], anchorID: "d",
                                        shift: false, command: true, clickCount: 2)
        XCTAssertEqual(remove.selection, ["d"])
        XCTAssertFalse(remove.opensLoupe, "⌘ double-click never opens the loupe")
        XCTAssertEqual(remove.drag, MacDragSelection(start: 0, base: ["a", "d"], adding: false))
    }

    func testShiftClickAddsRunFromAnchor() {
        let press = MacGridClick.press(at: 4, in: order, selection: ["a"], anchorID: "b",
                                       shift: true, command: false, clickCount: 1)
        XCTAssertEqual(press.selection, ["a", "b", "c", "d", "e"])
    }

    func testClickSlop() {
        XCTAssertTrue(MacGridClick.isClick(translation: .zero))
        XCTAssertTrue(MacGridClick.isClick(translation: CGSize(width: 3, height: 3)))
        XCTAssertFalse(MacGridClick.isClick(translation: CGSize(width: 10, height: 0)))
    }

    func testCellIndexIsNilInGapsAndAfterLastPhoto() {
        let p = MacGridMetrics.padding, pitch = metrics.cellSize + MacGridMetrics.spacing
        XCTAssertEqual(metrics.cellIndex(at: CGPoint(x: p + 50, y: p + 50), count: 7), 0)
        XCTAssertEqual(metrics.cellIndex(at: CGPoint(x: p + pitch + 50, y: p + pitch + 50), count: 7), 4)
        // The gap between column 0 and 1.
        XCTAssertNil(metrics.cellIndex(at: CGPoint(x: p + 101, y: p + 50), count: 7))
        // Outer padding.
        XCTAssertNil(metrics.cellIndex(at: CGPoint(x: 1, y: 1), count: 7))
        // Row 2 holds only index 6; its second column is empty.
        XCTAssertNil(metrics.cellIndex(at: CGPoint(x: p + pitch + 50, y: p + 2 * pitch + 50), count: 7))
    }
}
