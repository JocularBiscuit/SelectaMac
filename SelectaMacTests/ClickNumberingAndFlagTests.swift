import XCTest
import SwiftData
@testable import SelectaMac

/// P / X toggle their flag, and clicking numbers photos only in numbering
/// mode (Instagram-style: click adds the next number, click again removes).
@MainActor
final class ClickNumberingAndFlagTests: XCTestCase {

    private func makeLibrary(_ names: [String]) throws -> Library {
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
        let project = library.createProject(named: "Click")
        library.add(ids: Set(names.map { "t|\($0)" }), to: project)
        library._setOpenedProjectForTesting(project)
        return library
    }

    private func flag(_ library: Library, _ name: String) -> Flag? { library.item(id: "t|\(name)")?.flag }
    private func number(_ library: Library, _ name: String) -> Int? { library.item(id: "t|\(name)")?.postOrder }
    private func ids(_ names: String...) -> Set<String> { Set(names.map { "t|\($0)" }) }

    // MARK: Flags

    func testPickTogglesOnASinglePhoto() throws {
        let library = try makeLibrary(["A"])
        for key in MacPhotoKey.action(for: "p").map({ [$0] }) ?? [] {
            key.apply(to: ids("A"), in: library)
            XCTAssertEqual(flag(library, "A"), .pick)
            key.apply(to: ids("A"), in: library)
            XCTAssertEqual(flag(library, "A"), Flag.none, "P on a picked photo unflags it")
        }
        let reject = try XCTUnwrap(MacPhotoKey.action(for: "x"))
        reject.apply(to: ids("A"), in: library)
        reject.apply(to: ids("A"), in: library)
        XCTAssertEqual(flag(library, "A"), Flag.none, "X on a rejected photo unflags it")
    }

    func testPickOnAPhotoRejectedSwitchesFlag() throws {
        let library = try makeLibrary(["A"])
        library.batchToggleFlag(.reject, ids: ids("A"))
        library.batchToggleFlag(.pick, ids: ids("A"))
        XCTAssertEqual(flag(library, "A"), .pick)
    }

    func testMultiSelectionSetsThenRemovesFlagForAll() throws {
        let library = try makeLibrary(["A", "B", "C"])
        library.batchToggleFlag(.pick, ids: ids("A"))
        // Mixed: not all picked → set on all.
        library.batchToggleFlag(.pick, ids: ids("A", "B", "C"))
        XCTAssertEqual(["A", "B", "C"].map { flag(library, $0) }, [.pick, .pick, .pick])
        // All picked → remove from all.
        library.batchToggleFlag(.pick, ids: ids("A", "B", "C"))
        XCTAssertEqual(["A", "B", "C"].compactMap { flag(library, $0) }, [Flag](repeating: .none, count: 3))
    }

    func testFlagToggleLeavesSelectionAndCursorAlone() throws {
        let library = try makeLibrary(["A", "B"])
        library.selection = ids("A", "B")
        library.cursorID = "t|B"
        library.batchToggleFlag(.pick, ids: library.selection)
        library.batchToggleFlag(.pick, ids: library.selection)
        XCTAssertEqual(library.selection, ids("A", "B"))
        XCTAssertEqual(library.cursorID, "t|B")
    }

    func testUnflagKeyAlwaysClearsAndUnknownIDsAreIgnored() throws {
        let library = try makeLibrary(["A"])
        library.batchToggleFlag(.pick, ids: ids("A"))
        library.batchToggleFlag(.none, ids: ids("A"))
        XCTAssertEqual(flag(library, "A"), Flag.none)
        library.batchToggleFlag(.pick, ids: ["missing"])
        XCTAssertEqual(flag(library, "A"), Flag.none)
    }

    // MARK: Pure click state machine

    func testClickAppendsInClickOrderAndRemoveClosesUp() {
        var machine = MacClickNumbering()
        var order: [String: Int] = [:]
        for id in ["c", "a", "d", "b"] {
            order = machine.click(id, clickCount: 1, order: order, isNumbering: true).order ?? order
        }
        XCTAssertEqual(order, ["c": 1, "a": 2, "d": 3, "b": 4], "numbers follow the click order")
        XCTAssertEqual(MacPostOrderEdit.nextNumber(in: order), 5)
        order = machine.click("a", clickCount: 1, order: order, isNumbering: true).order ?? order
        XCTAssertEqual(order, ["c": 1, "d": 2, "b": 3], "removing 2 moves the later ones up, no gap")
        order = machine.click("a", clickCount: 1, order: order, isNumbering: true).order ?? order
        XCTAssertEqual(order["a"], 4, "a removed photo comes back at the end")
    }

    func testOutsideNumberingModeClicksNeverChangeNumbers() {
        var machine = MacClickNumbering()
        let order = ["a": 1, "b": 2]
        for count in [1, 2, 3] {
            let outcome = machine.click("c", clickCount: count, order: order, isNumbering: false)
            XCTAssertNil(outcome.order)
            XCTAssertEqual(outcome.opensLoupe, count >= 2)
            XCTAssertNil(machine.click("a", clickCount: count, order: order, isNumbering: false).order)
        }
    }

    func testDoubleClickOpensWithoutNumbering() {
        var machine = MacClickNumbering()
        let start = ["a": 1]
        let first = machine.click("b", clickCount: 1, order: start, isNumbering: true)
        XCTAssertEqual(first.order, ["a": 1, "b": 2])
        XCTAssertFalse(first.opensLoupe)
        let second = machine.click("b", clickCount: 2, order: first.order ?? [:], isNumbering: true)
        XCTAssertEqual(second.order, start, "the first click is taken back")
        XCTAssertTrue(second.opensLoupe)
        // A double-click on a numbered photo keeps it numbered.
        var again = MacClickNumbering()
        let removed = again.click("a", clickCount: 1, order: start, isNumbering: true)
        XCTAssertEqual(again.click("a", clickCount: 2, order: removed.order ?? [:], isNumbering: true).order, start)
    }

    func testDoubleClickWithoutAPrecedingClickChangesNothing() {
        var machine = MacClickNumbering()
        let outcome = machine.click("a", clickCount: 2, order: ["a": 1], isNumbering: true)
        XCTAssertNil(outcome.order)
        XCTAssertTrue(outcome.opensLoupe)
    }

    func testTypedNumberInsertsWithoutGap() {
        let order = ["a": 1, "b": 2, "c": 3]
        XCTAssertEqual(MacPostOrderEdit.placing("n", at: 2, in: order), ["a": 1, "n": 2, "b": 3, "c": 4])
        XCTAssertEqual(MacPostOrderEdit.placing("n", at: 40, in: order), ["a": 1, "b": 2, "c": 3, "n": 4])
        XCTAssertEqual(MacPostOrderEdit.placing("c", at: 1, in: order), ["c": 1, "a": 2, "b": 3])
        XCTAssertEqual(MacPostOrderEdit.compacted(["a": 2, "b": 7]), ["a": 1, "b": 2])
    }

    // MARK: Through the project actions

    func testActionsClickNumberOnlyInNumberingMode() throws {
        let library = try makeLibrary(["A", "B", "C"])
        let actions = MacProjectActions(library: library)
        XCTAssertFalse(actions.clickNumber(id: "t|A"))
        XCTAssertNil(number(library, "A"), "a click outside numbering mode never numbers")
        actions.setNumbering(true)
        actions.clickNumber(id: "t|B")
        actions.clickNumber(id: "t|A")
        actions.clickNumber(id: "t|C")
        XCTAssertEqual([number(library, "B"), number(library, "A"), number(library, "C")], [1, 2, 3])
        XCTAssertEqual(library.nextClickNumber, 4)
        actions.clickNumber(id: "t|B")
        XCTAssertNil(number(library, "B"))
        XCTAssertEqual([number(library, "A"), number(library, "C")], [1, 2])
        XCTAssertEqual(actions.numberedThisSession, ["t|A", "t|C"])
        actions.setNumbering(false)
        actions.clickNumber(id: "t|B")
        XCTAssertNil(number(library, "B"), "after Done, clicks no longer number")
    }

    func testActionsDoubleClickOpensAndLeavesNumbersAlone() throws {
        let library = try makeLibrary(["A", "B"])
        let actions = MacProjectActions(library: library)
        actions.setNumbering(true)
        actions.clickNumber(id: "t|A")
        XCTAssertFalse(actions.clickNumber(id: "t|B"))
        XCTAssertTrue(actions.clickNumber(id: "t|B", clickCount: 2))
        XCTAssertEqual(number(library, "A"), 1)
        XCTAssertNil(number(library, "B"), "double-click does not count as add + remove")
    }

    func testKeyboardNumberKeysKeepTheOrderGapFree() throws {
        let library = try makeLibrary(["A", "B", "C", "D"])
        let actions = MacProjectActions(library: library)
        actions.setNumbering(true)
        for name in ["A", "B", "C"] { actions.clickNumber(id: "t|\(name)") }
        actions.moveNumber(id: "t|C", by: -1)
        XCTAssertEqual([number(library, "A"), number(library, "C"), number(library, "B")], [1, 2, 3])
        actions.typeNumberDigit("9", target: "t|D")
        actions.commitNumberBuffer()
        XCTAssertEqual(number(library, "D"), 4, "a typed number past the end lands last")
        actions.toggleNumber(id: "t|A")
        XCTAssertEqual(Set(library.numberedItems.compactMap(\.postOrder)), [1, 2, 3])
    }
}
