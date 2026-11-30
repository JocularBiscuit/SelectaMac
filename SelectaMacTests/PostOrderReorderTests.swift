import XCTest
import SwiftData
@testable import SelectaMac

/// Drag-reorder in the grid / list while sorted by Number.
@MainActor
final class PostOrderReorderTests: XCTestCase {
    // Shown: A1 B2 C3 (numbered) then u v (unnumbered).
    private let numberedOrder = ["a", "b", "c"]
    private let displayed = ["a", "b", "c", "u", "v"]
    private let numbered: Set<String> = ["a", "b", "c"]

    private func drop(_ moving: [String], at gap: Int, order: [String]? = nil, shown: [String]? = nil) -> [String]? {
        MacPostOrderReorder.sequence(numberedOrder: order ?? numberedOrder, displayed: shown ?? displayed,
                                     numbered: Set(order ?? numberedOrder), moving: moving, gap: gap)
    }

    func testUnnumberedBetweenNumberedTakesThatNumber() {
        // u between A and B → A1 u2 B3 C4.
        XCTAssertEqual(drop(["u"], at: 1), ["a", "u", "b", "c"])
        // Right after the last numbered photo → becomes the next number.
        XCTAssertEqual(drop(["u"], at: 3), ["a", "b", "c", "u"])
        // At the very front → 1.
        XCTAssertEqual(drop(["v"], at: 0), ["v", "a", "b", "c"])
    }

    func testUnnumberedAmongUnnumberedStaysUnnumbered() {
        XCTAssertNil(drop(["v"], at: 4))
        XCTAssertNil(drop(["u"], at: 5))
    }

    func testNumberedToTheVeryEndBecomesLast() {
        XCTAssertEqual(drop(["a"], at: 5), ["b", "c", "a"])
        XCTAssertEqual(drop(["a"], at: 4), ["b", "c", "a"])
        // Already last: nothing changes.
        XCTAssertNil(drop(["c"], at: 5))
    }

    func testMoveWithinNumbered() {
        XCTAssertEqual(drop(["c"], at: 0), ["c", "a", "b"])
        XCTAssertEqual(drop(["a"], at: 2), ["b", "a", "c"])
        // Dropped onto its own place: no change.
        XCTAssertNil(drop(["b"], at: 1))
        XCTAssertNil(drop(["b"], at: 2))
    }

    func testSeveralKeepScreenOrder() {
        // C and u dragged together to the front: C1 u2 A3 B4.
        XCTAssertEqual(drop(["u", "c"], at: 0), ["c", "u", "a", "b"])
        // Mixed to the far end: only the numbered one moves (to last).
        XCTAssertEqual(drop(["a", "v"], at: 5), ["b", "c", "a"])
    }

    func testHiddenNumberedPhotosKeepTheirPlace() {
        // Filter hides B: shown A C u. Dropping u between A and C puts it
        // before C, B stays between A and the new photo.
        let result = drop(["u"], at: 1, order: ["a", "b", "c"], shown: ["a", "c", "u"])
        XCTAssertEqual(result, ["a", "b", "u", "c"])
    }

    func testGridInsertionGaps() {
        // 3 columns at 160pt: pitch 163, cell 160.
        let width = 3 * 160 + 2 * MacGridMetrics.spacing + 2 * MacGridMetrics.padding
        let m = MacGridMetrics(width: width, size: 160)
        XCTAssertEqual(m.columns, 3)
        XCTAssertEqual(m.insertion(at: CGPoint(x: 10, y: 10), count: 7)?.index, 0)
        XCTAssertEqual(m.insertion(at: CGPoint(x: 150, y: 10), count: 7)?.index, 1)
        XCTAssertEqual(m.insertion(at: CGPoint(x: 480, y: 10), count: 7)?.index, 3)    // end of row 1
        XCTAssertEqual(m.insertion(at: CGPoint(x: 10, y: 200), count: 7)?.index, 3)    // start of row 2
        XCTAssertEqual(m.insertion(at: CGPoint(x: 480, y: 400), count: 7)?.index, 7)   // past the last photo
        XCTAssertEqual(m.insertion(at: CGPoint(x: 480, y: 900), count: 6)?.index, 6)
        // Past the end of a full last row, the line sits at that row's right edge.
        let end = m.insertion(at: CGPoint(x: 10, y: 900), count: 6)
        XCTAssertEqual(end?.y, MacGridMetrics.padding + 163)
    }

    func testReorderRenumbersTheProject() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: AssetRecord.self, CardSession.self, ProjectRecord.self, configurations: config)
        let library = Library(context: ModelContext(container), defaults: TestDefaults.make())

        let names = ["A", "B", "C", "U"]
        let items = names.map { CardItem(id: "test-card|\($0.lowercased())", baseName: $0, fileDate: Date()) }
        library._setItemsForTesting(items)
        let project = ProjectRecord(name: "P")
        project.itemIDs = items.map(\.id)
        library._setOpenedProjectForTesting(project)
        library.setPostOrderSequence(["test-card|a", "test-card|b", "test-card|c"])
        let actions = MacProjectActions(library: library)
        actions.setSort(.postingOrder)
        XCTAssertTrue(actions.canReorderByDrag)

        let shown = library.filteredItems.map(\.id)
        XCTAssertEqual(shown, ["test-card|a", "test-card|b", "test-card|c", "test-card|u"])
        actions.reorder(moving: ["test-card|u"], toGap: 1, displayed: shown)
        XCTAssertEqual(library.item(id: "test-card|u")?.postOrder, 2)
        XCTAssertEqual(library.item(id: "test-card|b")?.postOrder, 3)
        XCTAssertEqual(library.item(id: "test-card|c")?.postOrder, 4)

        // Descending or another sort: no drag-reorder.
        actions.toggleSortDirection()
        XCTAssertFalse(actions.canReorderByDrag)
    }

    /// ⌘Z (Edit ▸ Undo and the toolbar button) takes the last number back
    /// while numbering, and undoes ratings / flags otherwise.
    func testUndoRoutesToLastNumberWhileNumbering() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: AssetRecord.self, CardSession.self, ProjectRecord.self, configurations: config)
        let library = Library(context: ModelContext(container), defaults: TestDefaults.make())
        let items = ["A", "B"].map { CardItem(id: "test-card|\($0.lowercased())", baseName: $0, fileDate: Date()) }
        library._setItemsForTesting(items)
        let project = ProjectRecord(name: "P")
        project.itemIDs = items.map(\.id)
        library._setOpenedProjectForTesting(project)
        let actions = MacProjectActions(library: library)

        library.setRating(3, for: "test-card|a")
        XCTAssertEqual(actions.undoTarget, .rating)
        XCTAssertTrue(actions.canUndo)

        actions.setNumbering(true)
        XCTAssertEqual(actions.undoTarget, .lastNumber)
        XCTAssertFalse(actions.canUndo, "nothing numbered yet, even though a rating could be undone")
        actions.toggleNumber(id: "test-card|a")
        actions.toggleNumber(id: "test-card|b")
        XCTAssertTrue(actions.canUndo)

        actions.undo()
        XCTAssertNil(library.item(id: "test-card|b")?.postOrder)
        XCTAssertEqual(library.item(id: "test-card|a")?.postOrder, 1)
        XCTAssertEqual(library.item(id: "test-card|a")?.rating, 3, "the rating is untouched while numbering")

        actions.setNumbering(false)
        XCTAssertEqual(actions.undoTarget, .rating)
        actions.undo()
        XCTAssertEqual(library.item(id: "test-card|a")?.rating, 0)
        XCTAssertEqual(library.item(id: "test-card|a")?.postOrder, 1, "numbers stay when undoing a rating")
        MacProjectLayout.set(.grid)
    }
}
