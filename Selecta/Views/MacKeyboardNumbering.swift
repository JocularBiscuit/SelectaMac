import SwiftUI

/// Pure rules for the keyboard-driven posting order, kept out of the views so
/// they can be unit tested: the one "current photo" cursor, which key means
/// what, the typed-number buffer and the two list edits (append in click
/// order, move one place earlier / later).

// MARK: - Current photo (cursor)

/// The ONE "current photo" of a project: the photo the keyboard is on. Arrows
/// move it, a click sets it, Space / Return open it, ←/→ in the loupe move
/// it, and when the loupe closes it sits on the photo last shown there. It
/// lives on `Library.cursorID`, so the grid, the list and the loupe share it.
enum MacCursor {
    /// The current photo among `ids` (display order): the cursor when it is
    /// listed, else the last photo selected (a selection made without the
    /// keyboard), else the first. Nil only for an empty list.
    static func current(cursor: String?, in ids: [String], selection: [String] = []) -> String? {
        if let cursor, ids.contains(cursor) { return cursor }
        let listed = Set(ids)
        if let picked = selection.last(where: listed.contains) { return picked }
        return ids.first
    }

    /// Index of the current photo in `ids`, 0 when nothing is listed.
    static func index(cursor: String?, in ids: [String], selection: [String] = []) -> Int {
        guard let id = current(cursor: cursor, in: ids, selection: selection),
              let index = ids.firstIndex(of: id) else { return 0 }
        return index
    }
}

// MARK: - Keys

/// What a key press does to the posting order.
enum MacNumberKeyAction: Equatable {
    /// N: unnumbered → next number, numbered → removed (the rest close up).
    case toggleCurrent
    /// ⇧N: the selection gets the next numbers, in click order.
    case numberSelection
    /// ⌥← / ⌥→ (list: also ⌥↑ / ⌥↓): one place earlier (-1) or later (+1).
    case move(Int)
    /// 0–9 while numbering mode is on: builds a number.
    case digit(Character)
}

enum MacNumberKeys {
    /// The four modifiers that change a key's meaning (SwiftUI also reports
    /// `.numericPad` on arrow keys, which must not count).
    private static let relevant: EventModifiers = [.shift, .option, .command, .control]

    /// The numbering action for a key press, or nil when it isn't one.
    /// ⌘N, ⇧⌘N and ⌥⌘N are menu items and never arrive here (they carry ⌘).
    static func action(key: KeyEquivalent, characters: String, modifiers: EventModifiers,
                       isNumbering: Bool, isList: Bool) -> MacNumberKeyAction? {
        let mods = modifiers.intersection(relevant)
        if mods == .option {
            switch key {
            case .leftArrow: return .move(-1)
            case .rightArrow: return .move(1)
            case .upArrow where isList: return .move(-1)
            case .downArrow where isList: return .move(1)
            default: return nil
            }
        }
        let text = characters.lowercased()
        if text == "n" {
            if mods.isEmpty { return .toggleCurrent }
            if mods == .shift { return .numberSelection }
            return nil
        }
        if isNumbering, mods.isEmpty, text.count == 1, let digit = text.first, digit.isASCII, digit.isNumber {
            return .digit(digit)
        }
        return nil
    }
}

// MARK: - Typed number

/// The digits typed so far in numbering mode ("1", "12"). Leading zeros are
/// dropped and the length is capped, so the value is always a sensible
/// posting number (1…9999) or nil while empty.
struct MacNumberBuffer: Equatable {
    static let maxDigits = 4
    /// Pause after the last key before the number is applied on its own.
    static let autoCommitDelay: TimeInterval = 1.5

    private(set) var digits = ""

    var isEmpty: Bool { digits.isEmpty }
    var value: Int? { Int(digits) }
    /// "Number: 12" for the small overlay near the photo.
    var display: String { "Number: \(digits)" }

    /// Adds a digit. False when it is not a digit, a leading zero or the
    /// buffer is full.
    @discardableResult
    mutating func append(_ character: Character) -> Bool {
        guard character.isASCII, character.isNumber else { return false }
        if digits.isEmpty, character == "0" { return false }
        guard digits.count < Self.maxDigits else { return false }
        digits.append(character)
        return true
    }

    mutating func backspace() {
        if !digits.isEmpty { digits.removeLast() }
    }

    mutating func clear() { digits = "" }
}

// MARK: - List edits

enum MacPostOrderEdit {
    /// `order` with every id of `ids` that has no number yet given the next
    /// numbers after the highest one, in the order of `ids`. Numbered photos
    /// keep their number. Nil when nothing changes.
    static func appending(_ ids: [String], to order: [String: Int]) -> [String: Int]? {
        var result = order
        var next = (order.values.max() ?? 0) + 1
        for id in ids where result[id] == nil {
            result[id] = next
            next += 1
        }
        return result == order ? nil : result
    }

    /// `order` after moving `id` one place earlier (`delta` < 0) or later
    /// (> 0): it swaps numbers with its neighbour in the numbered sequence,
    /// so gaps elsewhere stay as they are. Nil for an unnumbered photo or
    /// when it is already first / last.
    static func moving(_ id: String, by delta: Int, in order: [String: Int]) -> [String: Int]? {
        guard delta != 0, let number = order[id] else { return nil }
        let neighbour: (key: String, value: Int)?
        if delta < 0 {
            neighbour = order.filter { $0.value < number }.max { $0.value < $1.value }
        } else {
            neighbour = order.filter { $0.value > number }.min { $0.value < $1.value }
        }
        guard let neighbour else { return nil }
        var result = order
        result[id] = neighbour.value
        result[neighbour.key] = number
        return result
    }
}
