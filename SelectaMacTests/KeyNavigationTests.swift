import XCTest
import SwiftUI
@testable import SelectaMac

/// Arrow-key maths for the list, grid and loupe, and which key events
/// (first press vs. held repeat) are acted on.
final class KeyNavigationTests: XCTestCase {

    // MARK: List (↑/↓ and ←/→ step one row)

    func testListDownAndRightGoForward() {
        XCTAssertEqual(MacKeyNavigation.listIndex(from: 2, key: .downArrow, count: 5), 3)
        XCTAssertEqual(MacKeyNavigation.listIndex(from: 2, key: .rightArrow, count: 5), 3)
    }

    func testListUpAndLeftGoBack() {
        XCTAssertEqual(MacKeyNavigation.listIndex(from: 2, key: .upArrow, count: 5), 1)
        XCTAssertEqual(MacKeyNavigation.listIndex(from: 2, key: .leftArrow, count: 5), 1)
    }

    func testListClampsAtBothEnds() {
        XCTAssertEqual(MacKeyNavigation.listIndex(from: 0, key: .upArrow, count: 5), 0)
        XCTAssertEqual(MacKeyNavigation.listIndex(from: 0, key: .leftArrow, count: 5), 0)
        XCTAssertEqual(MacKeyNavigation.listIndex(from: 4, key: .downArrow, count: 5), 4)
        XCTAssertEqual(MacKeyNavigation.listIndex(from: 4, key: .rightArrow, count: 5), 4)
    }

    func testListStaleIndexIsClampedFirst() {
        // A filter shrank the list from 10 rows to 3 while row 9 was current.
        XCTAssertEqual(MacKeyNavigation.listIndex(from: 9, key: .upArrow, count: 3), 1)
        XCTAssertEqual(MacKeyNavigation.listIndex(from: 9, key: .downArrow, count: 3), 2)
        XCTAssertEqual(MacKeyNavigation.listIndex(from: -4, key: .downArrow, count: 3), 1)
    }

    func testListHoldingDownWalksToTheEndAndStays() {
        var index = 0
        for _ in 0..<20 { index = MacKeyNavigation.listIndex(from: index, key: .downArrow, count: 6) ?? -1 }
        XCTAssertEqual(index, 5)
    }

    func testListEmptyOrOtherKeyIsNil() {
        XCTAssertNil(MacKeyNavigation.listIndex(from: 0, key: .downArrow, count: 0))
        XCTAssertNil(MacKeyNavigation.listIndex(from: 1, key: .return, count: 5))
        XCTAssertNil(MacKeyNavigation.listIndex(from: 1, key: KeyEquivalent("p"), count: 5))
    }

    func testLinearStep() {
        XCTAssertEqual(MacKeyNavigation.linearStep(for: .leftArrow), -1)
        XCTAssertEqual(MacKeyNavigation.linearStep(for: .upArrow), -1)
        XCTAssertEqual(MacKeyNavigation.linearStep(for: .rightArrow), 1)
        XCTAssertEqual(MacKeyNavigation.linearStep(for: .downArrow), 1)
        XCTAssertNil(MacKeyNavigation.linearStep(for: .space))
    }

    // MARK: Grid (←/→ one photo, ↑/↓ one row)

    func testGridLeftRightMoveOnePhoto() {
        XCTAssertEqual(MacKeyNavigation.gridIndex(from: 5, key: .leftArrow, columns: 4, count: 20), 4)
        XCTAssertEqual(MacKeyNavigation.gridIndex(from: 5, key: .rightArrow, columns: 4, count: 20), 6)
    }

    func testGridUpDownMoveOneRow() {
        XCTAssertEqual(MacKeyNavigation.gridIndex(from: 5, key: .upArrow, columns: 4, count: 20), 1)
        XCTAssertEqual(MacKeyNavigation.gridIndex(from: 5, key: .downArrow, columns: 4, count: 20), 9)
    }

    func testGridClampsToFirstAndLastPhoto() {
        XCTAssertEqual(MacKeyNavigation.gridIndex(from: 2, key: .upArrow, columns: 4, count: 10), 0)
        XCTAssertEqual(MacKeyNavigation.gridIndex(from: 0, key: .leftArrow, columns: 4, count: 10), 0)
        // Last row is partial: ↓ from index 7 lands on the last photo.
        XCTAssertEqual(MacKeyNavigation.gridIndex(from: 7, key: .downArrow, columns: 4, count: 10), 9)
        XCTAssertEqual(MacKeyNavigation.gridIndex(from: 9, key: .rightArrow, columns: 4, count: 10), 9)
    }

    func testGridStaleIndexAndZeroColumns() {
        XCTAssertEqual(MacKeyNavigation.gridIndex(from: 50, key: .leftArrow, columns: 4, count: 10), 8)
        // Width not measured yet (0 columns): ↓ still moves one photo.
        XCTAssertEqual(MacKeyNavigation.gridIndex(from: 3, key: .downArrow, columns: 0, count: 10), 4)
        XCTAssertNil(MacKeyNavigation.gridIndex(from: 0, key: .downArrow, columns: 4, count: 0))
        XCTAssertNil(MacKeyNavigation.gridIndex(from: 0, key: .return, columns: 4, count: 10))
    }

    // MARK: Phases (held keys)

    func testListensToRepeats() {
        XCTAssertTrue(MacKeyNavigation.phases.contains(.down))
        XCTAssertTrue(MacKeyNavigation.phases.contains(.repeat))
        XCTAssertFalse(MacKeyNavigation.phases.contains(.up))
    }

    func testArrowsActOnRepeat() {
        for key in [KeyEquivalent.upArrow, .downArrow, .leftArrow, .rightArrow] {
            XCTAssertTrue(MacKeyNavigation.accepts(key, phase: .down))
            XCTAssertTrue(MacKeyNavigation.accepts(key, phase: .repeat))
        }
    }

    func testOtherKeysActOnFirstPressOnly() {
        for key in [KeyEquivalent("p"), KeyEquivalent("5"), KeyEquivalent("x"), .return, .space, .escape] {
            XCTAssertTrue(MacKeyNavigation.accepts(key, phase: .down))
            XCTAssertFalse(MacKeyNavigation.accepts(key, phase: .repeat))
        }
    }
}
