import XCTest
import SwiftData
@testable import SelectaMac

/// Drag-reorder in the grid and the Arrange sheet (hit-testing, insert
/// index, results) and the Numbered tab.
@MainActor
final class DragReorderAndNumberedTests: XCTestCase {

    private func makeLibrary(_ names: [String], numbered: [String] = []) throws -> (Library, MacProjectActions) {
        let container = try ModelContainer(
            for: AssetRecord.self, CardSession.self, ProjectRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let library = Library(context: ModelContext(container), defaults: TestDefaults.make())
        library._setItemsForTesting(names.map {
            CardItem(id: "t|\($0)", baseName: $0, rawURL: nil, jpegURL: nil, videoURL: nil,
                     rawSize: 0, jpegSize: 0, fileDate: Date(timeIntervalSince1970: 1_000_000),
                     rating: 0, flag: .none, label: nil)
        })
        let project = library.createProject(named: "Drag")
        library.add(ids: Set(names.map { "t|\($0)" }), to: project)
        library._setOpenedProjectForTesting(project)
        if !numbered.isEmpty { library.setPostOrderSequence(numbered.map { "t|\($0)" }) }
        return (library, MacProjectActions(library: library))
    }

    private func t(_ names: String...) -> [String] { names.map { "t|\($0)" } }

    // MARK: canReorderByDrag

    func testCanReorderWhenSortedByNumberAscending() throws {
        let (library, actions) = try makeLibrary(["A", "B"], numbered: ["A", "B"])
        library.sortKey = .postingOrder
        library.sortAscending = true
        XCTAssertTrue(actions.canReorderByDrag)
        library.sortAscending = false
        XCTAssertFalse(actions.canReorderByDrag)
        library.sortKey = .captureTime
        XCTAssertFalse(actions.canReorderByDrag)
    }

    func testCanReorderInNumberedTabWhateverTheSort() throws {
        let (library, actions) = try makeLibrary(["A", "B"], numbered: ["A", "B"])
        library.sortKey = .filename
        library.sortAscending = false
        library.projectFolder = .numbered
        XCTAssertTrue(actions.canReorderByDrag)
    }

    func testCanReorderInNumberingModeToo() throws {
        let (library, actions) = try makeLibrary(["A", "B"], numbered: ["A"])
        library.sortKey = .postingOrder
        library.sortAscending = true
        actions.setNumbering(true)
        XCTAssertTrue(actions.isNumbering)
        XCTAssertTrue(actions.canReorderByDrag)
    }

    // MARK: Numbered tab

    func testNumberedTabShowsOnlyNumberedInPostingOrderIgnoringSort() throws {
        let (library, _) = try makeLibrary(["A", "B", "C", "D"], numbered: ["C", "A", "D"])
        library.projectFolder = .numbered
        for (key, asc) in [(SortKey.filename, true), (.filename, false), (.captureTime, false), (.postingOrder, false)] {
            library.sortKey = key
            library.sortAscending = asc
            XCTAssertEqual(library.filteredItems.map(\.id), t("C", "A", "D"), "\(key) \(asc)")
        }
        XCTAssertEqual(library.filteredItems.compactMap(\.postOrder), [1, 2, 3])
    }

    func testNumberedTabEmptyWithoutNumbers() throws {
        let (library, _) = try makeLibrary(["A", "B"])
        library.projectFolder = .numbered
        XCTAssertTrue(library.filteredItems.isEmpty)
        library.projectFolder = .all
        XCTAssertEqual(library.filteredItems.count, 2)
    }

    func testNumberedTabPrunesSelectionToNumbered() throws {
        let (library, _) = try makeLibrary(["A", "B"], numbered: ["A"])
        library.selection = Set(t("A", "B"))
        library.projectFolder = .numbered
        XCTAssertEqual(library.selection, Set(t("A")))
    }

    func testMapFilterFollowsNumberedTab() {
        XCTAssertEqual(MapFilter(folder: .numbered).scope, .numbered)
    }

    func testShortcutForNumberedTab() {
        XCTAssertEqual(ShortcutCatalog.showNumbered.title, "Show Numbered")
        XCTAssertTrue(ShortcutCatalog.entries(.grid).contains { $0.title == "Show Numbered" })
    }

    // MARK: Reorder results (grid)

    func testReorderInNumberedTabRenumbers() throws {
        let (library, actions) = try makeLibrary(["A", "B", "C", "D"], numbered: ["A", "B", "C", "D"])
        library.projectFolder = .numbered
        let shown = library.filteredItems.map(\.id)
        // Drag A into the gap between C and D (gap 3).
        actions.reorder(moving: t("A"), toGap: 3, displayed: shown)
        XCTAssertEqual(library.numberedItems.map(\.baseName), ["B", "C", "A", "D"])
        XCTAssertEqual(library.filteredItems.map(\.baseName), ["B", "C", "A", "D"])
    }

    func testReorderWorksInNumberingMode() throws {
        let (library, actions) = try makeLibrary(["A", "B", "C"], numbered: ["A", "B", "C"])
        library.sortKey = .postingOrder
        library.sortAscending = true
        actions.setNumbering(true)
        actions.reorder(moving: t("C"), toGap: 0, displayed: library.filteredItems.map(\.id))
        XCTAssertEqual(library.numberedItems.map(\.baseName), ["C", "A", "B"])
    }

    func testReorderIgnoredWhenNotInPostingOrder() throws {
        let (library, actions) = try makeLibrary(["A", "B", "C"], numbered: ["A", "B", "C"])
        library.sortKey = .filename
        library.sortAscending = true
        actions.reorder(moving: t("C"), toGap: 0, displayed: library.filteredItems.map(\.id))
        XCTAssertEqual(library.numberedItems.map(\.baseName), ["A", "B", "C"])
    }

    // MARK: Grid hit-testing / insert index

    func testGridInsertionBetweenPhotos() {
        let m = MacGridMetrics(width: 900, size: 160)
        let pitch = m.cellSize + MacGridMetrics.spacing
        let y = MacGridMetrics.padding + 10
        // Right of cell 1's middle → gap 2 (between photo 2 and 3, 1-based).
        let p = CGPoint(x: MacGridMetrics.padding + 2 * pitch - 4, y: y)
        XCTAssertEqual(m.insertion(at: p, count: 10)?.index, 2)
        // Left edge of the grid → gap 0; far right → end of the first row.
        XCTAssertEqual(m.insertion(at: CGPoint(x: 0, y: y), count: 10)?.index, 0)
        XCTAssertEqual(m.insertion(at: CGPoint(x: 5000, y: y), count: 100)?.index, m.columns)
        // Second row, first column.
        let row2 = CGPoint(x: MacGridMetrics.padding + 3, y: MacGridMetrics.padding + pitch + 5)
        XCTAssertEqual(m.insertion(at: row2, count: 100)?.index, m.columns)
        // Below the last photo → after it.
        XCTAssertEqual(m.insertion(at: CGPoint(x: 100, y: 9000), count: 7)?.index, 7)
    }

    func testGridPressHitTestsTheCell() {
        let m = MacGridMetrics(width: 900, size: 160)
        let pitch = m.cellSize + MacGridMetrics.spacing
        XCTAssertEqual(m.cellIndex(at: CGPoint(x: MacGridMetrics.padding + 5, y: MacGridMetrics.padding + 5), count: 5), 0)
        XCTAssertEqual(m.cellIndex(at: CGPoint(x: MacGridMetrics.padding + pitch + 5, y: MacGridMetrics.padding + 5), count: 5), 1)
        XCTAssertNil(m.cellIndex(at: CGPoint(x: MacGridMetrics.padding + pitch * CGFloat(m.columns) + 1, y: 10), count: 5))
    }

    // MARK: Release (click vs drag, numbering mode)

    func testReleaseAfterDragReordersToTheInsertion() {
        var drag = MacReorderDrag(pressedID: "t|A", moving: ["t|A"])
        drag.isDragging = true
        drag.insertion = MacGridInsertion(index: 3, x: 0, y: 0)
        XCTAssertEqual(MacGridClick.release(drag, translation: CGSize(width: 90, height: 0), isNumbering: false,
                                            startIndex: 0, endIndex: 3), .reorder(gap: 3))
        // Numbering mode: a drag past the slop reorders, it never numbers.
        drag = MacReorderDrag(pressedID: "t|A", moving: ["t|A"], numbersOnClick: true)
        drag.isDragging = true
        drag.insertion = MacGridInsertion(index: 2, x: 0, y: 0)
        XCTAssertEqual(MacGridClick.release(drag, translation: CGSize(width: 90, height: 0), isNumbering: true,
                                            startIndex: 0, endIndex: 2), .reorder(gap: 2))
    }

    func testReleaseWithoutDragClicks() {
        let numbering = MacReorderDrag(pressedID: "t|A", moving: ["t|A"], numbersOnClick: true)
        XCTAssertEqual(MacGridClick.release(numbering, translation: CGSize(width: 2, height: 1), isNumbering: true,
                                            startIndex: 4, endIndex: 4), .numberClick)
        XCTAssertEqual(MacGridClick.release(numbering, translation: CGSize(width: 2, height: 1), isNumbering: true,
                                            startIndex: 4, endIndex: 5), .nothing)
        XCTAssertEqual(MacGridClick.release(numbering, translation: .zero, isNumbering: false,
                                            startIndex: 4, endIndex: 4), .nothing)
        let plain = MacReorderDrag(pressedID: "t|A", moving: ["t|A", "t|B"])
        XCTAssertEqual(MacGridClick.release(plain, translation: .zero, isNumbering: false,
                                            startIndex: 0, endIndex: 0), .selectOnly)
    }

    // MARK: Arrange sheet

    func testArrangeGridSlots() {
        let m = MacArrangeGridMetrics(width: 760)
        let pad = MacArrangeGridMetrics.padding, gap = MacArrangeGridMetrics.spacing
        let cell = m.cellWidth
        XCTAssertGreaterThan(m.columns, 3)
        // Left half of tile 1 → before it; right half → after it.
        let row0 = pad + 10
        XCTAssertEqual(m.slot(at: CGPoint(x: pad + (cell + gap) + 5, y: row0), count: 20), 1)
        XCTAssertEqual(m.slot(at: CGPoint(x: pad + (cell + gap) + cell - 5, y: row0), count: 20), 2)
        // Second row starts at index `columns`.
        let row1 = pad + m.tileHeight + gap + 10
        XCTAssertEqual(m.slot(at: CGPoint(x: pad + 3, y: row1), count: 20), m.columns)
        // Past the last tile → the end.
        XCTAssertEqual(m.slot(at: CGPoint(x: pad + 3, y: 99_999), count: 5), 5)
        XCTAssertEqual(m.tileIndex(at: CGPoint(x: pad + 5, y: row0), count: 20), 0)
        XCTAssertNil(m.tileIndex(at: CGPoint(x: pad + 5, y: 99_999), count: 20))
        XCTAssertNil(m.tileIndex(at: CGPoint(x: 2, y: row0), count: 20))
    }

    func testArrangeMoveSequence() {
        let ids = ["a", "b", "c", "d"]
        XCTAssertEqual(MacArrangeMove.sequence(ids: ids, moved: "a", to: 3), ["b", "c", "a", "d"])
        XCTAssertEqual(MacArrangeMove.sequence(ids: ids, moved: "d", to: 0), ["d", "a", "b", "c"])
        XCTAssertEqual(MacArrangeMove.sequence(ids: ids, moved: "a", to: 4), ["b", "c", "d", "a"])
        XCTAssertNil(MacArrangeMove.sequence(ids: ids, moved: "b", to: 1))
        XCTAssertNil(MacArrangeMove.sequence(ids: ids, moved: "b", to: 2))
        XCTAssertNil(MacArrangeMove.sequence(ids: ids, moved: "x", to: 2))
    }

    func testArrangeListRowSlot() {
        XCTAssertEqual(MacArrangeMove.rowSlot(y: 0, rowHeight: 56, count: 5), 0)
        XCTAssertEqual(MacArrangeMove.rowSlot(y: 27, rowHeight: 56, count: 5), 0)
        XCTAssertEqual(MacArrangeMove.rowSlot(y: 29, rowHeight: 56, count: 5), 1)
        XCTAssertEqual(MacArrangeMove.rowSlot(y: 9999, rowHeight: 56, count: 5), 5)
        XCTAssertEqual(MacArrangeMove.rowSlot(y: -40, rowHeight: 56, count: 5), 0)
    }

    /// The sheet's gesture space starts at the padded grid's corner, so a
    /// press on tile 2 dragged left past tile 1's left half lands in slot 0.
    func testArrangeSheetDragFromTileTwoToFront() {
        let m = MacArrangeGridMetrics(width: 760)
        let pad = MacArrangeGridMetrics.padding, gap = MacArrangeGridMetrics.spacing
        let cell = m.cellWidth, y = pad + m.tileHeight / 2
        let start = CGPoint(x: pad + (cell + gap) + cell / 2, y: y)
        XCTAssertEqual(m.tileIndex(at: start, count: 8), 1)
        XCTAssertEqual(m.slot(at: CGPoint(x: pad + cell / 2 - 1, y: y), count: 8), 0)
        XCTAssertEqual(MacArrangeMove.sequence(ids: ["a", "b", "c"], moved: "b", to: 0), ["b", "a", "c"])
        // Outside the padded grid no tile is picked up.
        XCTAssertNil(m.tileIndex(at: CGPoint(x: pad - 2, y: y), count: 8))
    }

    func testArrangeListRowIndex() {
        XCTAssertEqual(MacArrangeMove.rowIndex(y: 60, rowHeight: 56, count: 3), 1)
        XCTAssertNil(MacArrangeMove.rowIndex(y: -1, rowHeight: 56, count: 3))
        XCTAssertNil(MacArrangeMove.rowIndex(y: 170, rowHeight: 56, count: 3))
    }

    func testArrangeMoveRenumbersTheProject() throws {
        let (library, _) = try makeLibrary(["A", "B", "C"], numbered: ["A", "B", "C"])
        let ids = try XCTUnwrap(MacArrangeMove.sequence(ids: library.numberedItems.map(\.id), moved: "t|C", to: 0))
        library.setPostOrderSequence(ids)
        XCTAssertEqual(library.numberedItems.map(\.baseName), ["C", "A", "B"])
        XCTAssertEqual(library.numberedItems.compactMap(\.postOrder), [1, 2, 3])
    }
}
