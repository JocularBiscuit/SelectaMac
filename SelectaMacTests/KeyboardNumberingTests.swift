import XCTest
import SwiftUI
import SwiftData
@testable import SelectaMac

/// Keyboard numbering: the current-photo cursor, which key does what, the
/// typed-number buffer, move earlier / later and numbering in click order.
@MainActor
final class KeyboardNumberingTests: XCTestCase {

    // MARK: Cursor

    func testCursorIsTheCursorWhenListed() {
        XCTAssertEqual(MacCursor.current(cursor: "b", in: ["a", "b", "c"], selection: ["a"]), "b")
    }

    func testStaleCursorFallsBackToLastSelectedThenFirst() {
        XCTAssertEqual(MacCursor.current(cursor: "x", in: ["a", "b", "c"], selection: ["a", "c", "gone"]), "c")
        XCTAssertEqual(MacCursor.current(cursor: nil, in: ["a", "b"], selection: []), "a")
        XCTAssertNil(MacCursor.current(cursor: "a", in: [], selection: []))
    }

    func testCursorIndex() {
        XCTAssertEqual(MacCursor.index(cursor: "c", in: ["a", "b", "c"]), 2)
        XCTAssertEqual(MacCursor.index(cursor: nil, in: []), 0)
    }

    func testPreviewStartsAtTheNumberedCursor() {
        XCTAssertEqual(MacPreviewLogic.startID(cursor: "b", numberedIDs: ["a", "b"]), "b")
        XCTAssertNil(MacPreviewLogic.startID(cursor: "c", numberedIDs: ["a", "b"]))
        XCTAssertNil(MacPreviewLogic.startID(cursor: nil, numberedIDs: ["a"]))
    }

    // MARK: Keys

    private func action(_ key: KeyEquivalent, _ chars: String, _ mods: EventModifiers = [],
                        numbering: Bool = false, list: Bool = false) -> MacNumberKeyAction? {
        MacNumberKeys.action(key: key, characters: chars, modifiers: mods, isNumbering: numbering, isList: list)
    }

    func testNAndShiftN() {
        XCTAssertEqual(action("n", "n"), .toggleCurrent)
        XCTAssertEqual(action("n", "N", .shift), .numberSelection)
        XCTAssertNil(action("n", "n", .command), "⌘N is New Project")
        XCTAssertNil(action("n", "N", [.command, .shift]), "⇧⌘N is the numbering menu item")
        XCTAssertNil(action("n", "n", [.command, .option]), "⌥⌘N is Set Number")
    }

    func testOptionArrows() {
        XCTAssertEqual(action(.leftArrow, "", .option), .move(-1))
        XCTAssertEqual(action(.rightArrow, "", [.option, .numericPad]), .move(1))
        XCTAssertNil(action(.upArrow, "", .option), "grid ⌥↑ is not a number key")
        XCTAssertEqual(action(.upArrow, "", .option, list: true), .move(-1))
        XCTAssertEqual(action(.downArrow, "", .option, list: true), .move(1))
        XCTAssertNil(action(.leftArrow, "", []))
        XCTAssertNil(action(.leftArrow, "", [.option, .shift]))
    }

    func testDigitsOnlyInNumberingMode() {
        XCTAssertEqual(action("4", "4", numbering: true), .digit("4"))
        XCTAssertEqual(action("0", "0", numbering: true), .digit("0"))
        XCTAssertNil(action("4", "4", numbering: false), "outside numbering mode digits stay stars")
        XCTAssertNil(action("4", "4", .shift, numbering: true))
        XCTAssertNil(action("p", "p", numbering: true))
    }

    // MARK: Buffer

    func testBufferBuildsAndEdits() {
        var buffer = MacNumberBuffer()
        XCTAssertNil(buffer.value)
        buffer.append("1"); buffer.append("2")
        XCTAssertEqual(buffer.value, 12)
        XCTAssertEqual(buffer.display, "Number: 12")
        buffer.backspace()
        XCTAssertEqual(buffer.value, 1)
        buffer.backspace(); buffer.backspace()
        XCTAssertTrue(buffer.isEmpty)
        XCTAssertNil(buffer.value)
    }

    func testBufferIgnoresLeadingZeroNonDigitsAndOverflow() {
        var buffer = MacNumberBuffer()
        XCTAssertFalse(buffer.append("0"))
        XCTAssertFalse(buffer.append("x"))
        for digit in "10203" { buffer.append(digit) }
        XCTAssertEqual(buffer.digits, "1020", "capped at \(MacNumberBuffer.maxDigits) digits")
        XCTAssertEqual(buffer.value, 1020)
    }

    // MARK: Edits

    func testAppendingNumbersInGivenOrderAndKeepsNumbered() {
        let order = ["a": 1, "b": 2]
        let result = MacPostOrderEdit.appending(["z", "b", "y"], to: order)
        XCTAssertEqual(result, ["a": 1, "b": 2, "z": 3, "y": 4])
        XCTAssertNil(MacPostOrderEdit.appending(["a"], to: order))
        XCTAssertEqual(MacPostOrderEdit.appending(["q"], to: [:]), ["q": 1])
    }

    func testMovingSwapsWithNeighbourAndKeepsGaps() {
        let order = ["a": 1, "b": 2, "c": 5]
        XCTAssertEqual(MacPostOrderEdit.moving("b", by: -1, in: order), ["a": 2, "b": 1, "c": 5])
        XCTAssertEqual(MacPostOrderEdit.moving("b", by: 1, in: order), ["a": 1, "b": 5, "c": 2])
        XCTAssertNil(MacPostOrderEdit.moving("a", by: -1, in: order), "already first")
        XCTAssertNil(MacPostOrderEdit.moving("c", by: 1, in: order), "already last")
        XCTAssertNil(MacPostOrderEdit.moving("x", by: 1, in: order), "unnumbered")
    }

    // MARK: Library + actions

    private func makeLibrary(_ names: [String]) throws -> (Library, ProjectRecord) {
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
        let project = library.createProject(named: "Keys")
        library.add(ids: Set(names.map { "t|\($0)" }), to: project)
        library._setOpenedProjectForTesting(project)
        return (library, project)
    }

    private func number(_ library: Library, _ name: String) -> Int? { library.item(id: "t|\(name)")?.postOrder }

    func testNToggleAppendsThenRemovesAndClosesUp() throws {
        let (library, _) = try makeLibrary(["A", "B", "C"])
        let actions = MacProjectActions(library: library)
        for name in ["A", "B", "C"] { actions.toggleNumber(id: "t|\(name)") }
        XCTAssertEqual([number(library, "A"), number(library, "B"), number(library, "C")], [1, 2, 3])
        actions.toggleNumber(id: "t|A")
        XCTAssertNil(number(library, "A"))
        XCTAssertEqual(number(library, "B"), 1)
        XCTAssertEqual(number(library, "C"), 2)
    }

    func testToggleAtCursorUsesTheCursorNotTheSelection() throws {
        let (library, _) = try makeLibrary(["A", "B", "C"])
        let actions = MacProjectActions(library: library)
        library.selection = ["t|A"]
        library.cursorID = "t|C"
        actions.toggleNumberAtCursor()
        XCTAssertEqual(number(library, "C"), 1)
        XCTAssertNil(number(library, "A"))
    }

    func testShiftNNumbersSelectionInClickOrder() throws {
        let (library, _) = try makeLibrary(["A", "B", "C", "D"])
        let actions = MacProjectActions(library: library)
        library.selection = ["t|C"]
        library.selection = ["t|C", "t|A"]
        library.selection = ["t|C", "t|A", "t|D"]
        actions.numberSelectionInOrder()
        XCTAssertEqual([number(library, "C"), number(library, "A"), number(library, "D")], [1, 2, 3])
        XCTAssertNil(number(library, "B"))
    }

    func testMoveEarlierAndLaterKeepsOthersShifted() throws {
        let (library, _) = try makeLibrary(["A", "B", "C"])
        let actions = MacProjectActions(library: library)
        for name in ["A", "B", "C"] { actions.toggleNumber(id: "t|\(name)") }
        actions.moveNumber(id: "t|C", by: -1)
        XCTAssertEqual([number(library, "A"), number(library, "C"), number(library, "B")], [1, 2, 3])
        actions.moveNumber(id: "t|C", by: 1)
        XCTAssertEqual([number(library, "A"), number(library, "B"), number(library, "C")], [1, 2, 3])
    }

    func testTypedNumberCommitsWithReturnAndMovesTheHolderLater() throws {
        let (library, _) = try makeLibrary(["A", "B", "C"])
        let actions = MacProjectActions(library: library)
        actions.toggleNumber(id: "t|A")          // A = 1
        actions.toggleNumber(id: "t|B")          // B = 2
        actions.typeNumberDigit("2", target: "t|C")
        XCTAssertEqual(actions.numberBuffer.display, "Number: 2")
        XCTAssertEqual(actions.numberBufferTarget, "t|C")
        actions.commitNumberBuffer()
        XCTAssertEqual(number(library, "C"), 2)
        XCTAssertEqual(number(library, "B"), 3, "the old holder moves later")
        XCTAssertFalse(actions.hasNumberBuffer)
    }

    func testTypedNumberCancelAndBackspace() throws {
        let (library, _) = try makeLibrary(["A"])
        let actions = MacProjectActions(library: library)
        actions.typeNumberDigit("7", target: "t|A")
        actions.typeNumberDigit("5", target: "t|A")
        actions.backspaceNumberBuffer()
        XCTAssertEqual(actions.numberBuffer.value, 7)
        actions.cancelNumberBuffer()
        XCTAssertNil(number(library, "A"))
        XCTAssertFalse(actions.hasNumberBuffer)
        actions.typeNumberDigit("3", target: "t|A")
        actions.backspaceNumberBuffer()
        XCTAssertFalse(actions.hasNumberBuffer, "emptying the buffer ends the entry")
    }

    func testTypedNumberAutoCommitsAfterAPause() async throws {
        let (library, _) = try makeLibrary(["A"])
        let actions = MacProjectActions(library: library)
        actions.numberAutoCommitDelay = 0.05
        actions.typeNumberDigit("4", target: "t|A")
        XCTAssertNil(number(library, "A"))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(number(library, "A"), 1, "typed 4 with nothing numbered lands at the end, no gap")
        XCTAssertFalse(actions.hasNumberBuffer)
    }

    func testTypingForAnotherPhotoAppliesThePreviousFirst() throws {
        let (library, _) = try makeLibrary(["A", "B"])
        let actions = MacProjectActions(library: library)
        actions.typeNumberDigit("1", target: "t|A")
        actions.typeNumberDigit("2", target: "t|B")
        XCTAssertEqual(number(library, "A"), 1)
        XCTAssertEqual(actions.numberBufferTarget, "t|B")
    }
}
