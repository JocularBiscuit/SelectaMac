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
    /// `order` renumbered 1…N in its current sequence (gaps closed).
    static func compacted(_ order: [String: Int]) -> [String: Int] {
        var result: [String: Int] = [:]
        for (index, entry) in order.sorted(by: { $0.value < $1.value }).enumerated() {
            result[entry.key] = index + 1
        }
        return result
    }

    /// The number the next added photo gets: one past the count, because the
    /// order is always kept as 1…N without gaps.
    static func nextNumber(in order: [String: Int]) -> Int { order.count + 1 }

    /// `order` with every id of `ids` that has no number yet given the next
    /// numbers, in the order of `ids`. Numbered photos keep their place (gaps
    /// left by older edits are closed first). Nil when nothing changes.
    static func appending(_ ids: [String], to order: [String: Int]) -> [String: Int]? {
        var result = compacted(order)
        var next = result.count + 1
        for id in ids where result[id] == nil {
            result[id] = next
            next += 1
        }
        return result == order ? nil : result
    }

    /// Click / N on one photo: unnumbered → the next number (click order),
    /// numbered → removed and everything after it moves up by one.
    static func toggled(_ id: String, in order: [String: Int]) -> [String: Int] {
        var result = compacted(order)
        if let removed = result[id] {
            result[id] = nil
            for (other, number) in result where number > removed { result[other] = number - 1 }
        } else {
            result[id] = result.count + 1
        }
        return result
    }

    /// A typed number: `id` is inserted at place `number` (clamped to
    /// 1…N, so typing 40 with 5 numbered puts it last); everything from there
    /// shifts one place later. The order stays 1…N, with no gap.
    static func placing(_ id: String, at number: Int, in order: [String: Int]) -> [String: Int] {
        var sequence = order.sorted { $0.value < $1.value }.map(\.key).filter { $0 != id }
        let index = max(0, min(number - 1, sequence.count))
        sequence.insert(id, at: index)
        var result: [String: Int] = [:]
        for (offset, key) in sequence.enumerated() { result[key] = offset + 1 }
        return result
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

// MARK: - Click numbering (numbering mode only)

/// The state machine behind clicking photos in numbering mode, Instagram
/// style: a click on an unnumbered photo adds it as the next number, a click
/// on a numbered one removes it (the later ones move up). Outside numbering
/// mode a click never changes numbers. A double-click opens the photo and
/// leaves the numbers as they were before it: its second click takes the
/// first click's change back, so it never counts as add + remove.
struct MacClickNumbering: Equatable {
    struct Outcome: Equatable {
        /// The new order, nil when nothing changes.
        var order: [String: Int]?
        /// The click was a double-click: open the photo.
        var opensLoupe: Bool
    }

    private var last: (id: String, before: [String: Int], after: [String: Int])?

    static func == (a: MacClickNumbering, b: MacClickNumbering) -> Bool {
        a.last?.id == b.last?.id && a.last?.after == b.last?.after
    }

    mutating func click(_ id: String, clickCount: Int, order: [String: Int], isNumbering: Bool) -> Outcome {
        guard isNumbering else {
            last = nil
            return Outcome(order: nil, opensLoupe: clickCount >= 2)
        }
        if clickCount >= 2 {
            defer { last = nil }
            if let last, last.id == id, last.after == order {
                return Outcome(order: last.before, opensLoupe: true)
            }
            return Outcome(order: nil, opensLoupe: true)
        }
        let after = MacPostOrderEdit.toggled(id, in: order)
        last = (id, order, after)
        return Outcome(order: after, opensLoupe: false)
    }

    /// Forget the last click (mode ended, order changed some other way).
    mutating func reset() { last = nil }
}
