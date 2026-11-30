import XCTest
import AppKit
@testable import SelectaMac

/// "Hold ⌥ to show shortcut hints": the state machine and the timed state,
/// driven without NSEvent.
@MainActor
final class ShortcutHintTests: XCTestCase {

    // MARK: Pure machine

    func testOptionAloneShowsAfterDelay() {
        var machine = ShortcutHintMachine()
        let token = machine.modifiersChanged(.option)
        XCTAssertNotNil(token)
        XCTAssertFalse(machine.isShowing, "not before the delay")
        machine.delayElapsed(token: token!)
        XCTAssertTrue(machine.isShowing)
    }

    func testReleaseHidesAtOnce() {
        var machine = ShortcutHintMachine()
        let token = machine.modifiersChanged(.option)!
        machine.delayElapsed(token: token)
        machine.modifiersChanged([])
        XCTAssertFalse(machine.isShowing)
        XCTAssertEqual(machine.phase, .idle)
    }

    func testReleaseBeforeDelayNeverShows() {
        var machine = ShortcutHintMachine()
        let token = machine.modifiersChanged(.option)!
        machine.modifiersChanged([])
        machine.delayElapsed(token: token)
        XCTAssertFalse(machine.isShowing)
    }

    func testStaleDelayFromEarlierPressIsIgnored() {
        var machine = ShortcutHintMachine()
        let first = machine.modifiersChanged(.option)!
        machine.modifiersChanged([])
        let second = machine.modifiersChanged(.option)!
        XCTAssertNotEqual(first, second)
        machine.delayElapsed(token: first)
        XCTAssertFalse(machine.isShowing, "the first press's timer must not count")
        machine.delayElapsed(token: second)
        XCTAssertTrue(machine.isShowing)
    }

    func testKeyWhileOptionHeldCancelsUntilRelease() {
        var machine = ShortcutHintMachine()
        let token = machine.modifiersChanged(.option)!
        machine.otherInput()                      // e.g. ⌥E for a dead key
        machine.delayElapsed(token: token)
        XCTAssertFalse(machine.isShowing)
        // Still holding ⌥: no new delay starts.
        XCTAssertNil(machine.modifiersChanged(.option))
        // Release and press again: works normally.
        machine.modifiersChanged([])
        let again = machine.modifiersChanged(.option)!
        machine.delayElapsed(token: again)
        XCTAssertTrue(machine.isShowing)
    }

    func testOptionCommandComboNeverShows() {
        // ⌥⌘N: ⌥ down, ⌘ down, N, ⌘ up, ⌥ up.
        var machine = ShortcutHintMachine()
        let token = machine.modifiersChanged(.option)!
        machine.modifiersChanged([.option, .command])
        machine.otherInput()
        machine.modifiersChanged(.option)         // ⌘ released first
        machine.delayElapsed(token: token)
        XCTAssertFalse(machine.isShowing)
        XCTAssertEqual(machine.phase, .cancelled)
        machine.modifiersChanged([])
        XCTAssertEqual(machine.phase, .idle)
    }

    func testOptionAddedToHeldCommandNeverShows() {
        var machine = ShortcutHintMachine()
        XCTAssertNil(machine.modifiersChanged(.command))
        XCTAssertNil(machine.modifiersChanged([.command, .option]))
        XCTAssertNil(machine.modifiersChanged(.option), "⌘ let go, ⌥ still from the combo")
        XCTAssertFalse(machine.isShowing)
    }

    func testOtherModifierWhileShowingHides() {
        var machine = ShortcutHintMachine()
        let token = machine.modifiersChanged(.option)!
        machine.delayElapsed(token: token)
        machine.modifiersChanged([.option, .shift])
        XCTAssertFalse(machine.isShowing)
    }

    func testClickWhileShowingHides() {
        var machine = ShortcutHintMachine()
        let token = machine.modifiersChanged(.option)!
        machine.delayElapsed(token: token)
        machine.otherInput()                      // ⌥-click / ⌥-drag
        XCTAssertFalse(machine.isShowing)
    }

    func testCapsLockDoesNotCancel() {
        var machine = ShortcutHintMachine()
        let token = machine.modifiersChanged([.option, .capsLock])!
        machine.delayElapsed(token: token)
        XCTAssertTrue(machine.isShowing)
    }

    func testTypingWithoutOptionStaysIdle() {
        var machine = ShortcutHintMachine()
        machine.otherInput()
        XCTAssertEqual(machine.phase, .idle)
    }

    func testDeactivateHides() {
        var machine = ShortcutHintMachine()
        let token = machine.modifiersChanged(.option)!
        machine.delayElapsed(token: token)
        machine.deactivated()
        XCTAssertFalse(machine.isShowing)
    }

    // MARK: Timed state

    /// A scheduler that records delays and fires them on demand.
    @MainActor
    private final class ManualScheduler {
        var pending: [(TimeInterval, @MainActor () -> Void)] = []
        func fireAll() {
            let due = pending
            pending.removeAll()
            for (_, action) in due { action() }
        }
    }

    func testStateShowsAfterScheduledDelay() {
        let clock = ManualScheduler()
        let state = ShortcutHintState(delay: 0.4) { delay, action in clock.pending.append((delay, action)) }
        state.modifiersChanged(.option)
        XCTAssertFalse(state.isShowing)
        XCTAssertEqual(clock.pending.count, 1)
        XCTAssertEqual(clock.pending.first?.0, 0.4)
        clock.fireAll()
        XCTAssertTrue(state.isShowing)
        state.modifiersChanged([])
        XCTAssertFalse(state.isShowing)
    }

    func testStateOptionPlusKeyDoesNotShow() {
        let clock = ManualScheduler()
        let state = ShortcutHintState(delay: 0.4) { delay, action in clock.pending.append((delay, action)) }
        state.modifiersChanged(.option)
        state.otherInput()
        clock.fireAll()
        XCTAssertFalse(state.isShowing)
    }

    func testStateWithRealTimer() {
        let state = ShortcutHintState(delay: 0.05)
        state.modifiersChanged(.option)
        XCTAssertFalse(state.isShowing)
        let shown = expectation(description: "hints show after the delay")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if state.isShowing { shown.fulfill() }
        }
        wait(for: [shown], timeout: 2)
        state.modifiersChanged([])
        XCTAssertFalse(state.isShowing)
    }

    func testDefaultDelay() {
        XCTAssertEqual(ShortcutHintState.delay, 0.4, accuracy: 0.0001)
    }

    // MARK: Catalog entries used by the hints

    func testHintCatalogEntries() {
        XCTAssertEqual(ShortcutCatalog.rating(0).keys, "0")
        XCTAssertEqual(ShortcutCatalog.rating(5).keys, "5")
        XCTAssertEqual(ShortcutCatalog.label(.red)?.keys, "6")
        XCTAssertEqual(ShortcutCatalog.label(.blue)?.keys, "9")
        XCTAssertNil(ShortcutCatalog.label(.purple))
        XCTAssertEqual(ShortcutCatalog.gridKey.keys, "G")
        XCTAssertEqual(ShortcutCatalog.listKey.keys, "L")
        XCTAssertEqual(ShortcutCatalog.previewMode(.story).keys, "S")
        XCTAssertEqual(ShortcutCatalog.previewMode(.post).keys, "P")
        XCTAssertEqual(ShortcutCatalog.previewMode(.grid).keys, "G")
        XCTAssertEqual(ShortcutCatalog.setNumber.keys, "⌥⌘N")
        XCTAssertEqual(ShortcutCatalog.showPicks.keys, "⌘2")
    }
}
