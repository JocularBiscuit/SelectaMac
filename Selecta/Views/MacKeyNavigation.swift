import SwiftUI

/// Pure arrow-key maths for the grid, the list and the loupe, kept out of
/// the views so it can be unit tested.
///
/// Arrow keys accept auto-repeat (holding ↓ keeps moving); every other key
/// acts on the first press only, so holding P or 5 never toggles or
/// re-applies a mark over and over.
enum MacKeyNavigation {
    /// The phases the views' `onKeyPress` listens to. `.down` alone misses
    /// the repeats macOS sends while a key is held.
    static let phases: KeyPress.Phases = [.down, .repeat]

    /// True for the four arrow keys, the only keys that act on a repeat.
    static func isArrow(_ key: KeyEquivalent) -> Bool {
        key == .upArrow || key == .downArrow || key == .leftArrow || key == .rightArrow
    }

    /// Whether a key event should be handled: first presses always, held
    /// repeats only for arrows.
    static func accepts(_ key: KeyEquivalent, phase: KeyPress.Phases) -> Bool {
        phase != .repeat || isArrow(key)
    }

    /// One-dimensional step for the list and the loupe: ↑ and ← go back one
    /// photo, ↓ and → go forward one. Nil for any other key.
    static func linearStep(for key: KeyEquivalent) -> Int? {
        switch key {
        case .upArrow, .leftArrow: return -1
        case .downArrow, .rightArrow: return 1
        default: return nil
        }
    }

    /// The list's next row for an arrow key, clamped to the ends. A stale
    /// `current` (past the end after a filter shrank the list) is clamped
    /// first. Nil when the list is empty or the key is not an arrow.
    static func listIndex(from current: Int, key: KeyEquivalent, count: Int) -> Int? {
        guard count > 0, let step = linearStep(for: key) else { return nil }
        return clamp(clamp(current, count: count) + step, count: count)
    }

    /// The grid's next cell: ←/→ one photo, ↑/↓ one row of `columns`,
    /// clamped to the first and last photo.
    static func gridIndex(from current: Int, key: KeyEquivalent, columns: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let start = clamp(current, count: count)
        let rowStep = max(1, columns)
        let next: Int
        switch key {
        case .leftArrow: next = start - 1
        case .rightArrow: next = start + 1
        case .upArrow: next = start - rowStep
        case .downArrow: next = start + rowStep
        default: return nil
        }
        return clamp(next, count: count)
    }

    private static func clamp(_ index: Int, count: Int) -> Int {
        max(0, min(count - 1, index))
    }
}

/// Moves keyboard focus into the photos (grid, list) reliably.
///
/// Why not just `isFocused = true` in `onAppear`: a project opens from a
/// click in the sidebar, and that click's `List` makes itself first
/// responder while the event is still being handled, after the grid's
/// `onAppear` already ran. The sidebar then kept every key and nothing
/// happened until the grid was clicked. Asking again once the event is done
/// (next run loop turn, and once more a moment later for the end of the
/// click) lets the photos win.
enum MacContentFocus {
    static let settleDelay: TimeInterval = 0.15

    @MainActor
    static func claim(_ focus: FocusState<Bool>.Binding) {
        focus.wrappedValue = true
        DispatchQueue.main.async { focus.wrappedValue = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay) { focus.wrappedValue = true }
    }
}
